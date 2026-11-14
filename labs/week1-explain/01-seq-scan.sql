select count(*), sum(total_cents)
from orders
where status = 'cancelled';
