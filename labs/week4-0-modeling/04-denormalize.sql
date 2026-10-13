-- 正規化をあえて崩す（非正規化）。orders.total_cents を題材に、得るものと払うものを測る。
--   ./scripts/psql.sh labs/week4-0-modeling/04-denormalize.sql
--
-- 非正規化は、計算や結合で求められる値を、わざと重複して持つこと。
-- orders.total_cents は order_items の「単価 × 数量」の合計で、明細から必ず計算できる。
-- 03の手順どおりに分けるなら持たない列だが、このプロジェクトでは持っている
-- （ADR-0001「注文合計を orders.total_cents に非正規化した」）。
--
-- 持つかどうかは「速くなるか」だけでは決めない。重複させた値は、元の値とずれることがある。
-- ここでは、速さ（得るもの）と、ずれ（払うもの）の両方を見る。
--
-- 実行計画の読み方は week1 の README にある。各 explain で見るのは最後の Execution Time。
-- week2で足したインデックスがあるかどうかで、1の数字は変わる。

set statement_timeout = 0;

-- ---------------------------------------------------------------------------
-- 1. ユーザーの注文履歴20件（利用者が見る画面1つ分）
-- ---------------------------------------------------------------------------
\echo '== 1. ユーザーの注文履歴20件（利用者が見る画面1つ分） =='
-- user_id = 42 は、week2と同じく注文の多いユーザー。

-- 1-a. total_cents を読む
\echo '-- 1-a. total_cents を読む'
explain (analyze, buffers, costs off)
select id, ordered_at, status, total_cents
from orders
where user_id = 42
order by ordered_at desc
limit 20;

-- 1-b. total_cents を使わず、表示する20件ぶんだけ明細から毎回集計する
\echo '-- 1-b. total_cents を使わず、明細から毎回集計する'
explain (analyze, buffers, costs off)
select o.id, o.ordered_at, o.status,
       (select sum(i.quantity::bigint * i.unit_price_cents)
        from order_items i
        where i.order_id = o.id) as total
from orders o
where o.user_id = 42
order by o.ordered_at desc
limit 20;

-- ---------------------------------------------------------------------------
-- 2. 金額の大きい注文20件（管理画面の売上確認、など）
-- ---------------------------------------------------------------------------
\echo '== 2. 金額の大きい注文20件（管理画面の売上確認、など） =='
-- 金額で並べるには、全注文の金額が先に分かっていないといけない

-- 2-a. total_cents で並べる
\echo '-- 2-a. total_cents で並べる'
explain (analyze, buffers, costs off)
select id, user_id, total_cents
from orders
order by total_cents desc
limit 20;

-- 2-b. 明細から全注文の金額を集計してから並べる
\echo '-- 2-b. 明細から全注文の金額を集計してから並べる'
explain (analyze, buffers, costs off)
select order_id, sum(quantity::bigint * unit_price_cents) as total
from order_items
group by order_id
order by total desc
limit 20;

-- ---------------------------------------------------------------------------
-- 3. 払うもの：ずれていないかを確かめるコスト
-- ---------------------------------------------------------------------------
\echo '== 3. 払うもの：ずれていないかを確かめるコスト =='
-- 全注文について、total_cents と明細の合計を突き合わせ、合わない注文を数える。
-- 重複させた値を持つなら、このような検査を定期的に流すことになる。
-- left join にしているのは、明細が1行も無い注文も検査に含めるため
\timing on
select count(*) as "合わない注文の数"
from orders o
left join (
  select order_id, sum(quantity::bigint * unit_price_cents) as total
  from order_items
  group by order_id
) i on i.order_id = o.id
where o.total_cents <> coalesce(i.total, 0);
\timing off

-- ---------------------------------------------------------------------------
-- 4. 明細を1行足して、total_cents を直し忘れる
-- ---------------------------------------------------------------------------
\echo '== 4. 明細を1行足して、total_cents を直し忘れる =='
-- 「注文に明細を後から足す機能」を作ったが、合計を更新するコードを書き忘れた、という想定。
-- 足すのは注文1に、まだその注文に入っていない商品を1個。単価は今の商品価格を写す。
-- 最後に戻すので、元の表は変わらない
\echo '-- 注文1に明細を1行足す'
begin;
insert into order_items (order_id, line_no, product_id, quantity, unit_price_cents)
select 1,
       (select max(line_no) + 1 from order_items where order_id = 1),
       p.id, 1, p.price_cents
from products p
where not exists (
  select 1 from order_items i where i.order_id = 1 and i.product_id = p.id
)
order by p.id
limit 1;

-- 注文1の total_cents と、明細から計算した合計を並べる
\echo '-- 注文1の total_cents と明細の合計'
select o.id as order_id,
       o.total_cents,
       (select sum(i.quantity::bigint * i.unit_price_cents)
        from order_items i
        where i.order_id = o.id) as "明細の合計"
from orders o
where o.id = 1;
rollback;
