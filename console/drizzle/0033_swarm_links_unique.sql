-- Remove duplicate (task, correlation) link rows first (PR #135
-- review F-90): the earliest row of each pair survives.
DELETE FROM `swarm_links` WHERE `id` NOT IN (SELECT MIN(`id`) FROM `swarm_links` GROUP BY `task_id`, `correlation_id`);
--> statement-breakpoint
CREATE UNIQUE INDEX `swarm_links_task_correlation_unique` ON `swarm_links` (`task_id`, `correlation_id`);
