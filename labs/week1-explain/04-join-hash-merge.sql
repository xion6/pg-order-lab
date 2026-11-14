select p.category,
       count(*)                                    as line_count,
       sum(i.quantity)                             as units,
       sum(i.quantity::bigint * i.unit_price_cents) as revenue
from order_items i
join products p on p.id = i.product_id
group by p.category
order by revenue desc;
