select o.user_id,
       count(*)            as orders,
       sum(o.total_cents)  as revenue,
       max(o.ordered_at)   as last_order_at
from orders o
where o.status in ('paid', 'shipped')
group by o.user_id
order by revenue desc
limit 20;
