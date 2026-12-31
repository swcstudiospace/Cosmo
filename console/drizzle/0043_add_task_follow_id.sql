ALTER TABLE `tasks` ADD COLUMN `follow_id` text;
--> statement-breakpoint
UPDATE `tasks` SET `follow_id` = printf('%03d-%03d-%03d',
  (SELECT COUNT(*) FROM `tasks` AS earlier WHERE earlier.id < `tasks`.id) / 1000000,
  ((SELECT COUNT(*) FROM `tasks` AS earlier WHERE earlier.id < `tasks`.id) / 1000) % 1000,
  (SELECT COUNT(*) FROM `tasks` AS earlier WHERE earlier.id < `tasks`.id) % 1000);
--> statement-breakpoint
CREATE UNIQUE INDEX `tasks_follow_id_unique` ON `tasks` (`follow_id`);
