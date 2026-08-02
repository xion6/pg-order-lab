-- 制約の設計。「アプリでチェックしているから要らない」が通用しない理由を確認する。
--   ./scripts/psql.sh labs/week4-design/04-constraints.sql
--
-- アプリのチェックは、次のどれかで必ず抜ける。
--   - 別のコードパスから更新された（バッチ、管理画面、手作業のSQL）
--   - 同時実行の隙間に入られた（week3で見たとおり）
--   - リリース順序の都合で、古いコードが一時的に動いていた
-- DBの制約は、どの経路から来ても効く最後の防御線になる。

-- ---------------------------------------------------------------------------
-- 1. NULLの三値論理
-- ---------------------------------------------------------------------------
-- NULLは「値が無い」であって「空」でも「0」でもない。比較結果はtrue/falseではなくunknown
select
  null = null       as "null = null",       -- unknown（trueではない）
  null <> 'a'       as "null <> 'a'",       -- unknown
  null is null      as "null is null",      -- true
  'a' in (null, 'a') as "in にnullが混ざる";  -- true

-- よくある事故: not in にNULLが混ざると、1件も返らなくなる
select count(*) as "not in （NULLあり）"
from products
where id not in (select product_id from order_items where order_id = -1 union all select null);

select count(*) as "not exists で書く"
from products p
where not exists (
  select 1 from order_items i where i.order_id = -1 and i.product_id = p.id
);

-- 一意制約とNULL: NULLは互いに異なる扱いなので、何行でも入る。
-- 「1つだけ許したい」なら NULLS NOT DISTINCT（PostgreSQL 15以降）を使う
--   create unique index ... on t (col) nulls not distinct;

-- ---------------------------------------------------------------------------
-- 2. check制約は最後の砦として機能するか
-- ---------------------------------------------------------------------------
-- アプリを完全に迂回して、在庫をマイナスにしてみる。
-- 意図的に失敗させるので、DOブロックで受け止める
begin;
do $$
begin
  update inventory set quantity = -1 where product_id = 1;
  raise notice '在庫がマイナスになった → check制約が無い';
exception when check_violation then
  -- 23514。week3の naive 実装のような穴があっても、ここで止まる
  raise notice '弾かれた: %', sqlerrm;
end $$;
rollback;

-- ---------------------------------------------------------------------------
-- 3. 外部キーの削除時の挙動
-- ---------------------------------------------------------------------------
-- on delete のオプションで意味がまったく変わる。
--   restrict / no action : 子がいれば親を消せない（既定。安全側）
--   cascade              : 子ごと消す（order_items は注文に完全従属なのでこれ）
--   set null             : 子の参照を外す（「削除されたユーザー」を残したいとき）
select
  conname as constraint,
  conrelid::regclass as child_table,
  confrelid::regclass as parent_table,
  case confdeltype
    when 'a' then 'no action' when 'r' then 'restrict'
    when 'c' then 'cascade'   when 'n' then 'set null' when 'd' then 'set default'
  end as on_delete
from pg_constraint
where contype = 'f' and connamespace = 'public'::regnamespace
order by conrelid::regclass::text;

-- 親を消そうとすると子の全件走査が走る。参照元にインデックスが無いと致命的
explain (costs off)
delete from products where id = 999999;

-- ---------------------------------------------------------------------------
-- 4. 遅延制約（トランザクションの最後まで判定を遅らせる）
-- ---------------------------------------------------------------------------
-- 「明細を入れ替える間だけ、一時的に合計が合わない」ような処理を書きたいとき、
-- 制約を deferrable にしておくと commit 時点だけで判定される
begin;
create table lab_deferred (
  id int primary key,
  -- deferrable initially deferred にすると、文の途中では違反していてもよい
  code text unique deferrable initially deferred
);
insert into lab_deferred values (1, 'a'), (2, 'b');
-- 一時的に重複させる（即時判定なら失敗するが、遅延なら通る）
update lab_deferred set code = 'b' where id = 1;
update lab_deferred set code = 'a' where id = 2;
commit;  -- ここで判定 → 通る

select * from lab_deferred order by id;
drop table lab_deferred;

-- ---------------------------------------------------------------------------
-- 5. 制約の追加を止めずにやる
-- ---------------------------------------------------------------------------
-- 既存の大きいテーブルに check や外部キーを足すと、全行の検証のために
-- テーブルをロックする。2段階に分ければ、ロック時間をほぼゼロにできる
begin;
alter table orders add constraint orders_total_reasonable
  check (total_cents < 100000000) not valid;   -- 既存行は検証しない。ロックは一瞬
commit;

-- 検証は別トランザクションで。SHARE UPDATE EXCLUSIVE なので書き込みは止まらない
alter table orders validate constraint orders_total_reasonable;

select conname, convalidated from pg_constraint where conname = 'orders_total_reasonable';

alter table orders drop constraint orders_total_reasonable;

-- まとめ:
--   制約は「入れると面倒」ではなく「入れないと調査が面倒」。
--   壊れたデータは、壊れた瞬間ではなく数か月後に発見される。
--   そのときデータの直し方を決めるコストのほうが、制約を書くコストよりずっと高い。
