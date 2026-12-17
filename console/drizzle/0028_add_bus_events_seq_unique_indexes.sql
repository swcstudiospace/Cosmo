-- Renumber any duplicate sequence values first (PR #135 review F-73):
-- databases written before the atomic F-1 assignment can hold duplicate
-- global_seq / task_seq values, which would fail the unique indexes
-- below mid-migration. Ranking by insertion id is a no-op on healthy
-- data (sequences there are already exactly id-ranked) and repairs
-- duplicates deterministically otherwise.
UPDATE `bus_events` SET `global_seq` = (SELECT COUNT(*) FROM `bus_events` AS `b` WHERE `b`.`id` <= `bus_events`.`id`);
--> statement-breakpoint
UPDATE `bus_events` SET `task_seq` = (SELECT COUNT(*) FROM `bus_events` AS `b` WHERE `b`.`task_id` = `bus_events`.`task_id` AND `b`.`id` <= `bus_events`.`id`) WHERE `task_id` IS NOT NULL;
--> statement-breakpoint
CREATE UNIQUE INDEX `bus_events_global_seq_unique` ON `bus_events` (`global_seq`);
--> statement-breakpoint
CREATE UNIQUE INDEX `bus_events_task_seq_unique` ON `bus_events` (`task_id`, `task_seq`);
