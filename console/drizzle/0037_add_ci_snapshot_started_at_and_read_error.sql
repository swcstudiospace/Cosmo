ALTER TABLE `ci_snapshots` ADD COLUMN `started_at` text;
--> statement-breakpoint
ALTER TABLE `ci_snapshots` ADD COLUMN `read_error` text;
