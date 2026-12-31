CREATE TABLE `bridge_projection_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`recorded_at` integer NOT NULL,
	`recorded_by` text NOT NULL,
	`health_json` text NOT NULL,
	`provider_json` text NOT NULL,
	`sync_json` text NOT NULL,
	`details_json` text NOT NULL,
	`conflicts_json` text NOT NULL,
	`conflicts_source` text NOT NULL
);
--> statement-breakpoint
CREATE TABLE `bridge_events` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`dispatch_id` text NOT NULL,
	`seq` integer NOT NULL,
	`class` text NOT NULL,
	`author` text NOT NULL,
	`payload_json` text NOT NULL,
	`ts` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE INDEX `bridge_events_dispatch_seq_idx` ON `bridge_events` (`dispatch_id`, `seq`);
--> statement-breakpoint
CREATE TABLE `bridge_action_requests` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`dispatch_id` text NOT NULL,
	`kind` text NOT NULL,
	`hitl_id` text,
	`payload_json` text NOT NULL,
	`request_id` text,
	`status` text DEFAULT 'pending' NOT NULL,
	`detail` text,
	`recorded_by` text NOT NULL,
	`created_at` integer NOT NULL,
	`completed_at` integer
);
--> statement-breakpoint
CREATE UNIQUE INDEX `bridge_action_requests_request_id_idx` ON `bridge_action_requests` (`request_id`);
--> statement-breakpoint
CREATE INDEX `bridge_action_requests_dispatch_id_idx` ON `bridge_action_requests` (`dispatch_id`, `id`);
