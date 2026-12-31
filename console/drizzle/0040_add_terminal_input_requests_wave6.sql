CREATE TABLE `terminal_input_requests` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`session_key` text NOT NULL,
	`kind` text NOT NULL,
	`payload_json` text NOT NULL,
	`request_id` text,
	`status` text DEFAULT 'pending' NOT NULL,
	`detail` text,
	`recorded_by` text NOT NULL,
	`created_at` integer NOT NULL,
	`completed_at` integer
);
--> statement-breakpoint
CREATE UNIQUE INDEX `terminal_input_requests_request_id_idx` ON `terminal_input_requests` (`request_id`);
--> statement-breakpoint
CREATE INDEX `terminal_input_requests_session_id_idx` ON `terminal_input_requests` (`session_key`, `id`);
