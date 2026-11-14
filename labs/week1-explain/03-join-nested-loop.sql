select o.id, o.ordered_at, p.name, i.quantity, i.unit_price_cents
from orders o
join order_items i on i.order_id = o.id
join products p on p.id = i.product_id
where o.id between 500000 and 500020
order by o.id, i.line_no;
