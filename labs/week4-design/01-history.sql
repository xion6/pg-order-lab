-- 履歴をどう残すか。
--   ./scripts/psql.sh labs/week4-design/01-history.sql
--
-- 状態を上書きするだけの設計は、障害調査で必ず詰まる。
--   「この注文はいつ paid になったのか」
--   「誰が cancelled にしたのか」
--   「そもそも pending を経由したのか」
-- updated_at を1つ持っているだけでは、どれにも答えられない。
--
-- 選択肢は3つ。
--   A. アプリで履歴テーブルにINSERTする（このプロジェクトの方式）
--   B. トリガで自動的にINSERTする。トリガとは、行の追加・更新・削除のたびに
--      DBが自動で実行する処理のこと
--   C. 状態を上書きせず、起きた出来事（イベント）を追記していき、現在の値は
--      それを集計して求める（イベントソーシング）
--
-- A は書き忘れる。B は書き忘れないし、SQLを直接叩いた更新も記録される。
-- 代わりに「誰が」の情報（アプリのユーザー）を渡しにくい。C は強力だが、
-- 現在値を取るのが常に集計になるので、注文一覧のようなクエリが重くなる。
--
-- ここでは B を試して、A との差を見る。

-- 変更前後の行をまるごと残す形にする。列を足したときに履歴側の修正が要らない
\echo '== 準備: 履歴の表 order_audit とトリガを作る =='
create table if not exists order_audit (
  id         bigint      generated always as identity primary key,
  order_id   bigint      not null,
  operation  text        not null check (operation in ('insert', 'update', 'delete')),
  -- 変更前後を JSONB（JSON形式のデータをそのまま入れられる型）で持つ。
  -- 列構成が変わっても壊れないが、型が失われるので集計には向かない。「調査用」と割り切る
  before     jsonb,
  after      jsonb,
  -- 誰が変えたかは、DB接続ユーザーではなくアプリのユーザーIDが欲しい。
  -- アプリ側で set_config('app.user_id', ...) してから更新する運用にする
  changed_by text        default current_setting('app.user_id', true),
  changed_at timestamptz not null default now()
);

create index if not exists idx_order_audit_order on order_audit (order_id, changed_at);

-- トリガから呼ばれる関数。tg_op に「どの操作か」、old と new に変更前後の行が入る
create or replace function log_order_change() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    insert into order_audit (order_id, operation, before, after)
    values (old.id, 'delete', to_jsonb(old), null);
    return old;
  elsif tg_op = 'UPDATE' then
    -- 変化のない更新まで記録すると、履歴がすぐに本体より大きくなる
    if to_jsonb(old) = to_jsonb(new) then
      return new;
    end if;
    insert into order_audit (order_id, operation, before, after)
    values (new.id, 'update', to_jsonb(old), to_jsonb(new));
    return new;
  else
    insert into order_audit (order_id, operation, before, after)
    values (new.id, 'insert', null, to_jsonb(new));
    return new;
  end if;
end;
$$;

-- orders への追加・更新・削除のあと、1行ごとに上の関数を呼ぶ
drop trigger if exists trg_orders_audit on orders;
create trigger trg_orders_audit
  after insert or update or delete on orders
  for each row execute function log_order_change();

-- 試す
\echo '== 試す: paid の注文1件を shipped にして、履歴を見る =='
begin;
select set_config('app.user_id', 'staff-42', true);

update orders set status = 'shipped', version = version + 1
where id = (select id from orders where status = 'paid' limit 1);

select order_id, operation, changed_by,
       before ->> 'status' as before_status,
       after  ->> 'status' as after_status
from order_audit
order by id desc limit 5;
commit;

-- コスト測定: トリガの有無で更新がどれだけ遅くなるか。\timing の表示時間を見比べる
\echo '== コスト測定: 2万行を更新する =='
\timing on
\echo '-- トリガあり'
update orders set updated_at = now() where id between 1 and 20000;
\echo '-- トリガを外す'
drop trigger trg_orders_audit on orders;
\echo '-- トリガなし'
update orders set updated_at = now() where id between 20001 and 40000;
\timing off

-- 後片付け（この実験を残したいなら db/migrations/ に移すこと）
\echo '== 後片付け =='
drop table order_audit;
drop function log_order_change();

-- 判断のポイント:
--   - 履歴は本体より速く育つ。保持期間と削除方法を最初に決める（03のパーティションが効く）
--   - JSONBで丸ごと持つと柔軟だが、あとから集計したくなったときに苦しい。
--     「調査に使う」のか「集計に使う」のかで形が変わる
--   - このプロジェクトの order_status_history は、状態遷移だけを普通の列で持ち、
--     状態値を CHECK 制約（入れてよい値の範囲をDBに決めさせる仕組み）で限定する中間案。
--     全列の履歴は要らないが、遷移は集計したい、という判断
