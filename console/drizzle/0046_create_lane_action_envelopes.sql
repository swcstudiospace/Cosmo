CREATE TABLE `lane_action_envelopes` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`entry_id` integer NOT NULL,
	`task_id` integer NOT NULL,
	`owner` text NOT NULL,
	`deadline` integer NOT NULL,
	`state` text DEFAULT 'pending' NOT NULL,
	`collected_by` text,
	`collected_at` integer,
	`created_at` integer NOT NULL,
	`updated_at` integer NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX `lane_action_envelopes_entry_id_unique` ON `lane_action_envelopes` (`entry_id`);
--> statement-breakpoint
CREATE INDEX `lane_action_envelopes_task_id_idx` ON `lane_action_envelopes` (`task_id`, `id`);
