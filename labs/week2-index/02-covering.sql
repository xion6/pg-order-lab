select o.ordered_at, o.total_cents, o.status
from orders o
where o.user_id = 42
  and o.ordered_at >= now() - interval '365 days'
order by o.ordered_at desc;
