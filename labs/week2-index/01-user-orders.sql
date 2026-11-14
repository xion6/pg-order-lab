select o.id, o.status, o.total_cents, o.ordered_at
from orders o
where o.user_id = 42
order by o.ordered_at desc, o.id desc
limit 20;
