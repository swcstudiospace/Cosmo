ALTER TABLE `templates` ADD COLUMN `usage_count` integer DEFAULT 0 NOT NULL;
--> statement-breakpoint
ALTER TABLE `templates` ADD COLUMN `last_used_at` integer;
