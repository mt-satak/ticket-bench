-- 正しさのチェック（docs/PLAN.md「正しさのチェック」）。
-- 定員超過、または reserved_count とチケット数が合わないイベントを出す。0 行なら正常。
--
-- 使い方（ローカル）:
--   docker compose exec -T mysql mysql -uroot -ppassword ticket_php < scripts/check_capacity.sql
--   docker compose exec -T mysql mysql -uroot -ppassword ticket_rust < scripts/check_capacity.sql
-- Laravel Cloud の MySQL（Percona Server 8.4.7）は、HAVING で SELECT にない列（reserved_count）を
-- 参照すると Unknown column になるので、SELECT と GROUP BY に含めている（判定の内容はプランの SQL と同じ）。
SELECT e.id, e.capacity, e.reserved_count, count(t.id) AS sold
  FROM events e LEFT JOIN tickets t ON t.event_id = e.id
 GROUP BY e.id, e.capacity, e.reserved_count
HAVING count(t.id) > e.capacity OR count(t.id) <> e.reserved_count;
