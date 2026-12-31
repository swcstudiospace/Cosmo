ALTER TABLE `tasks` ADD COLUMN `board_column` text;
--> statement-breakpoint
ALTER TABLE `tasks` ADD COLUMN `board_reason` text;
--> statement-breakpoint
ALTER TABLE `tasks` ADD COLUMN `board_updated_at` integer;
--> statement-breakpoint
ALTER TABLE `view_prefs` ADD COLUMN `board_hidden_columns` text;
