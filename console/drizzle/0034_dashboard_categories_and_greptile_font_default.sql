ALTER TABLE `dashboards` ADD COLUMN `category` text DEFAULT 'Uncategorised' NOT NULL;
--> statement-breakpoint
UPDATE `view_prefs` SET `font_stack` = 'greptile' WHERE `id` = 1;
