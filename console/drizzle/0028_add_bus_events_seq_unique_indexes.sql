-- Renumber any duplicate sequence values first (PR #135 review F-73):
-- databases written before the atomic F-1 assignment can hold duplicate
-- global_seq / task_seq values, which would fail the unique indexes
-- below mid-migration. Ranking by insertion id is a no-op on healthy
-- data (sequences there are already exactly id-ranked) and repairs
-- duplicates deterministically otherwise.
-- Consumer/rule cursors are remapped through the same renumbering
-- (PR #135 review F-93): the id<->seq mapping is snapshotted first,
-- each cursor is re-pointed at the same event row under its new
-- sequence, and any cursor past the end clamps to the new maximum.
CREATE TEMP TABLE `__seq_remap` AS SELECT `id`, `global_seq` AS `old_seq` FROM `bus_events`;
--> statement-breakpoint
UPDATE `bus_events` SET `global_seq` = (SELECT COUNT(*) FROM `bus_events` AS `b` WHERE `b`.`id` <= `bus_events`.`id`);
--> statement-breakpoint
UPDATE `bus_events` SET `task_seq` = (SELECT COUNT(*) FROM `bus_events` AS `b` WHERE `b`.`task_id` = `bus_events`.`task_id` AND `b`.`id` <= `bus_events`.`id`) WHERE `task_id` IS NOT NULL;
--> statement-breakpoint
UPDATE `consumers` SET `cursor` = (SELECT COUNT(*) FROM `bus_events` AS `b` WHERE `b`.`id` <= (SELECT `id` FROM `__seq_remap` WHERE `old_seq` = `consumers`.`cursor`)) WHERE `cursor` > 0 AND EXISTS (SELECT 1 FROM `__seq_remap` WHERE `old_seq` = `consumers`.`cursor`);
--> statement-breakpoint
UPDATE `consumer_rules` SET `cursor` = (SELECT COUNT(*) FROM `bus_events` AS `b` WHERE `b`.`id` <= (SELECT `id` FROM `__seq_remap` WHERE `old_seq` = `consumer_rules`.`cursor`)) WHERE `cursor` > 0 AND EXISTS (SELECT 1 FROM `__seq_remap` WHERE `old_seq` = `consumer_rules`.`cursor`);
--> statement-breakpoint
UPDATE `consumers` SET `cursor` = (SELECT COUNT(*) FROM `bus_events`) WHERE `cursor` > (SELECT COUNT(*) FROM `bus_events`);
--> statement-breakpoint
UPDATE `consumer_rules` SET `cursor` = (SELECT COUNT(*) FROM `bus_events`) WHERE `cursor` > (SELECT COUNT(*) FROM `bus_events`);
--> statement-breakpoint
DROP TABLE `__seq_remap`;
--> statement-breakpoint
CREATE UNIQUE INDEX `bus_events_global_seq_unique` ON `bus_events` (`global_seq`);
--> statement-breakpoint
CREATE UNIQUE INDEX `bus_events_task_seq_unique` ON `bus_events` (`task_id`, `task_seq`);
