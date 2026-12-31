ALTER TABLE `thread_entries` ADD COLUMN `exit_code` integer;
--> statement-breakpoint
ALTER TABLE `thread_entries` ADD COLUMN `batch_id` text;
--> statement-breakpoint
CREATE INDEX `thread_entries_task_batch_idx` ON `thread_entries` (`task_id`, `batch_id`) WHERE `batch_id` IS NOT NULL;
