ALTER TABLE `waves` ADD `status_changed_at` integer DEFAULT 0 NOT NULL;
--> statement-breakpoint
UPDATE `waves` SET `status_changed_at` = `updated_at`;
