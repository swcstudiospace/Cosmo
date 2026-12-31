CREATE TABLE `consumers` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`name` text NOT NULL,
	`description` text DEFAULT '' NOT NULL,
	`event_types` text NOT NULL,
	`cursor` integer DEFAULT 0 NOT NULL,
	`processed_total` integer DEFAULT 0 NOT NULL,
	`enabled` integer DEFAULT 1 NOT NULL,
	`seeded` integer DEFAULT 0 NOT NULL,
	`created_at` integer NOT NULL,
	`updated_at` integer NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX `consumers_name_unique` ON `consumers` (`name`);
--> statement-breakpoint
CREATE TABLE `consumer_rules` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`name` text NOT NULL,
	`event_type_pattern` text NOT NULL,
	`task_id_filter` integer,
	`action_kind` text DEFAULT 'thread-note' NOT NULL,
	`destination_task_id` integer,
	`cursor` integer DEFAULT 0 NOT NULL,
	`enabled` integer DEFAULT 1 NOT NULL,
	`created_at` integer NOT NULL
);
