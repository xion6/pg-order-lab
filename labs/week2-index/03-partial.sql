select o.id, o.user_id, o.ordered_at, o.total_cents
from orders o
where o.status = 'pending'
  and o.ordered_at < now() - interval '1 day'
order by o.ordered_at
limit 100;
