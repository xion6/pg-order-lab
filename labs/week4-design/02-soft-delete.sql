-- 論理削除。行を消す代わりに「消した日時」を入れて残しておく方式。
-- 入れるのは簡単だが、入れた瞬間に周りの前提が全部変わる。
--   ./scripts/psql.sh labs/week4-design/02-soft-delete.sql
--
-- このプロジェクトでは users と products に deleted_at がある。理由は明確で、
-- 過去の注文がそれらを参照しているため、本当に消す（物理削除）と履歴が壊れるから。
--
-- 代償を先に把握する。

\timing on

-- 1. 一意制約（重複禁止のルール）が効かなくなる
--    「メールアドレスは重複しない」を素直に unique にすると、
--    退会したユーザーと同じメールで再登録できなくなる。
--    このプロジェクトは部分インデックス（where 付きのインデックス。week2 の 03）で解決している
\echo '== 1. 一意制約（重複禁止のルール）が効かなくなる =='
\d users

-- 生きている行だけを対象にした一意制約。deleted_at が入った行は対象外
\echo '-- users のインデックス定義'
select indexdef from pg_indexes where tablename = 'users';

-- 確認: 同じメールでも、削除済みなら何行でも入る。生きている行は1件だけ。
-- 意図的に制約違反を起こすので、DOブロック（その場で書く小さなプログラム）で受け止める
-- （そのまま書くとpsqlがここで止まる。ON_ERROR_STOP=1 のため）
\echo '-- 同じメールアドレスで登録してみる'
begin;
insert into users (email, display_name, deleted_at)
values ('dup@example.test', '退会1', now()), ('dup@example.test', '退会2', now());
insert into users (email, display_name) values ('dup@example.test', '現役');

do $$
begin
  -- 大文字小文字が違うだけの2人目。lower(email) に張ったインデックスなので弾かれる
  insert into users (email, display_name) values ('DUP@example.test', '現役2');
  raise notice '入ってしまった → 一意制約が効いていない';
exception when unique_violation then
  raise notice '弾かれた: %', sqlerrm;
end $$;

select deleted_at is null as 生存, count(*)
from users where lower(email) = 'dup@example.test' group by 1;
rollback;

-- 2. 全部のクエリに条件が増える
--    書き忘れると、削除済みのデータが画面に出る。これはバグとして最後まで残りやすい。
--    対策の候補:
--      a. ビュー（SQLに名前を付けて表のように使える仕組み）を作って、アプリからはビューだけを見る
--      b. 行レベルセキュリティ(RLS。行ごとに見せる・見せないをDBが強制する機能)で強制する
--      c. アプリのORM層（SQLを自動生成する部品）で必ず付ける
\echo '== 2. 全部のクエリに条件が増える =='
create or replace view active_users as
  select * from users where deleted_at is null;

-- 3. 外部キーが「削除済みの行」を指せてしまう
--    orders.user_id は users(id) を参照するが、その users が論理削除されていても
--    外部キーは何も言わない。「消えたことになっている行を参照している注文」が普通に作れる。
--    整合性は「アプリが気をつける」ことでしか守れない。この穴を認識しておく
\echo '== 3. 外部キーが「削除済みの行」を指せてしまう =='
select count(*) as 退会ユーザーの注文数
from orders o join users u on u.id = o.user_id
where u.deleted_at is not null;

-- 4. インデックスが太る
--    削除済みの行もインデックスに残り続ける。
--    削除済みが増えるテーブルでは、部分インデックスにして生きている行だけを対象にする
--      create index ... on products (category) where deleted_at is null;

-- 5. いつ本当に消すのか
--    論理削除は「消していない」だけなので、個人情報の削除要求には応えられていない。
--    運用として次のどれかを決める必要がある:
--      - 一定期間後に物理削除する（参照している注文をどうするかも決める）
--      - 個人情報の列だけ匿名化して、行は残す（下の例）
--      - 参照側に必要な情報をコピーしておき、元は消せるようにする
\echo '== 5. いつ本当に消すのか（匿名化の例） =='
begin;
-- 匿名化の例: 統計に必要な情報は残し、個人を特定できる列だけ潰す
update users
set email = 'deleted-' || id || '@invalid',
    display_name = '退会ユーザー',
    deleted_at = coalesce(deleted_at, now())
where id = (select id from users where deleted_at is not null limit 1);
select id, email, display_name, deleted_at from users where deleted_at is not null limit 3;
rollback;

\timing off

\echo '== 後片付け =='
drop view active_users;

-- まとめ:
--   論理削除は「削除」ではなく「状態」。status 列の一種だと考えたほうが設計を間違えにくい。
--   本当に消せるものは物理削除する。消せない理由（履歴からの参照、監査）があるものだけ
--   論理削除にする。「とりあえず全テーブルに deleted_at」は、コストだけ払って
--   得るものが少ない典型例。
