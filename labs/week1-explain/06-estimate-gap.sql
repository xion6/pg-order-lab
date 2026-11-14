select count(*)
from orders
where extract(year from ordered_at) = 2026;
