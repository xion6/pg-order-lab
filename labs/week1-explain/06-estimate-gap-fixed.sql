select count(*)
from orders
where ordered_at >= date '2026-01-01'
  and ordered_at <  date '2027-01-01';
