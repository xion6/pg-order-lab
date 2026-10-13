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
-- week2で足したインデックスやキャッシュの状態によって、時間は変わる。

\echo '== 出力の読み方 =='
\echo '4-1と4-2は注文一覧ではなく実行計画を表示する。各EXPLAINの末尾のExecution Timeを比べる。'
\echo '4-3は全注文の合計の検査。合わない注文の数と、SELECT直後のTimeを見る。'
\echo '4-4は明細追加の前後で合計を比べる。表示した後、ROLLBACKで追加を取り消す。'

set statement_timeout = 0;

-- ---------------------------------------------------------------------------
-- 4-1. 注文履歴20件の速さを比べる
-- ---------------------------------------------------------------------------
\echo '== 4-1. 注文履歴20件の速さを比べる =='
-- user_id = 42 は、week2と同じく注文の多いユーザー。

-- 4-1-A. total_cents を読む
\echo '-- [4-1-A] 保存済みのtotal_centsを読む'
explain (analyze, buffers, costs off)
select id, ordered_at, status, total_cents
from orders
where user_id = 42
order by ordered_at desc
limit 20;

-- 4-1-B. total_cents を使わず、表示する20件ぶんだけ明細から毎回集計する
\echo '-- [4-1-B] 表示する20件の明細から、その場で合計を計算する'
explain (analyze, buffers, costs off)
select o.id, o.ordered_at, o.status,
       (select sum(i.quantity::bigint * i.unit_price_cents)
        from order_items i
        where i.order_id = o.id) as total
from orders o
where o.user_id = 42
order by o.ordered_at desc
limit 20;
\echo '読み方: 4-1-Aと4-1-Bの末尾のExecution Timeを比べる。今回は20件分の計算を省く効果。'

-- ---------------------------------------------------------------------------
-- 4-2. 金額上位20件の速さを比べる
-- ---------------------------------------------------------------------------
\echo '== 4-2. 金額上位20件の速さを比べる =='
-- 金額で並べるには、全注文の金額が先に分かっていないといけない

-- 4-2-A. total_cents で並べる
\echo '-- [4-2-A] 保存済みのtotal_centsで並べる'
explain (analyze, buffers, costs off)
select id, user_id, total_cents
from orders
order by total_cents desc
limit 20;

-- 4-2-B. 明細から全注文の金額を集計してから並べる
\echo '-- [4-2-B] 全注文の明細から合計を計算してから並べる'
explain (analyze, buffers, costs off)
select order_id, sum(quantity::bigint * unit_price_cents) as total
from order_items
group by order_id
order by total desc
limit 20;
\echo '読み方: 4-2-Aと4-2-Bの末尾のExecution Timeを比べる。4-1の時間差とも比べる。'
\echo '金額上位20件を決めるには、先に候補の注文の合計が要る。4-2-Bでは全注文分を計算する。'

-- ---------------------------------------------------------------------------
-- 4-3. 全注文の合計を検査する
-- ---------------------------------------------------------------------------
\echo '== 4-3. 全注文の合計を検査する =='
-- 全注文について、total_cents と明細の合計を突き合わせ、合わない注文を数える。
-- 重複させた値を持つなら、変更時に両方を揃え、必要に応じてこのような検査を行う。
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
\echo '読み方: 0なら検査した時点では全部一致。0より大きければ、その件数の注文でずれている。'
\echo 'Timeは全注文を検査する時間。読む計算を省く代わりに、更新と検査の手間が生じる。'

-- ---------------------------------------------------------------------------
-- 4-4. 明細追加後の合計を確かめる
-- ---------------------------------------------------------------------------
\echo '== 4-4. 明細追加後の合計を確かめる =='
-- 「注文に明細を後から足す機能」を作ったが、合計を更新するコードを書き忘れた、という想定。
-- 足すのは注文1に、まだその注文に入っていない商品を1個。単価は今の商品価格を写す。
-- 最後に戻すので、元の表は変わらない
begin;
\echo '-- [4-4 変更前] 保存済みの合計と、明細から計算した合計'
with amounts as (
  select o.id as order_id,
         o.total_cents,
         (select coalesce(sum(i.quantity::bigint * i.unit_price_cents), 0)
          from order_items i
          where i.order_id = o.id) as items_total
  from orders o
  where o.id = 1
)
select order_id, total_cents, items_total as "明細の合計",
       items_total - total_cents as "差額"
from amounts;

\echo '-- [4-4 操作] 注文1に明細を1行足す。orders.total_centsは更新しない'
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
\echo '読み方: INSERT 0 1の最後の1は、明細が1行追加できたという意味。'

-- 注文1の total_cents と、明細から計算した合計を並べる
\echo '-- [4-4 変更後] 明細を足した後、合計は揃っているか'
with amounts as (
  select o.id as order_id,
         o.total_cents,
         (select coalesce(sum(i.quantity::bigint * i.unit_price_cents), 0)
          from order_items i
          where i.order_id = o.id) as items_total
  from orders o
  where o.id = 1
)
select order_id, total_cents, items_total as "明細の合計",
       items_total - total_cents as "差額"
from amounts;
\echo '読み方: 差額は「明細の合計 - 保存済みの合計」。0なら一致、0以外なら不一致。'
\echo '追加後に明細の合計だけ増えたら、DBは保存済みの合計を自動で更新してくれなかった。'
\echo '明細を変更する機能では、保存済みの合計の更新も同じトランザクションに入れる必要がある。'
rollback;
\echo 'ROLLBACKで追加を取り消した。元の注文1に戻っている。'
