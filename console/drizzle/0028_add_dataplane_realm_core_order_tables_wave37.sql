CREATE TABLE `dataplane_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`store_key` text NOT NULL,
	`state` text NOT NULL,
	`detail` text DEFAULT '' NOT NULL,
	`metrics` text DEFAULT '{}' NOT NULL,
	`recorded_by` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `realm_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`sandbox_key` text NOT NULL,
	`state` text NOT NULL,
	`detail` text DEFAULT '' NOT NULL,
	`session_id` text,
	`host` text,
	`recorded_by` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `core_orders` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`order_ref` text NOT NULL,
	`title` text NOT NULL,
	`state` text NOT NULL,
	`detail` text DEFAULT '' NOT NULL,
	`task_id` integer,
	`recorded_by` text NOT NULL,
	`recorded_at` integer NOT NULL
);
