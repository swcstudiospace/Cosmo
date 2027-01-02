ALTER TABLE `thread_entries` ADD COLUMN `intent_owner` text;
--> statement-breakpoint
ALTER TABLE `thread_entries` ADD COLUMN `intent_deadline` integer;
--> statement-breakpoint
ALTER TABLE `thread_entries` ADD COLUMN `intent_state` text;
--> statement-breakpoint
ALTER TABLE `thread_entries` ADD COLUMN `intent_collected_by` text;
--> statement-breakpoint
ALTER TABLE `thread_entries` ADD COLUMN `intent_collected_at` integer;
