CREATE TABLE `swarm_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`correlation_id` text NOT NULL,
	`seq` integer NOT NULL,
	`swarm_state` text NOT NULL,
	`counts` text NOT NULL,
	`lanes` text NOT NULL,
	`tasks` text NOT NULL,
	`recorded_by` text NOT NULL,
	`source_note` text DEFAULT '' NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `swarm_links` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`correlation_id` text NOT NULL,
	`created_at` integer NOT NULL
);
