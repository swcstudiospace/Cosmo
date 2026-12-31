CREATE TABLE `outbox` (
	`event_id` text PRIMARY KEY NOT NULL,
	`subject` text NOT NULL,
	`envelope` text NOT NULL,
	`occurred_at` text NOT NULL,
	`aggregate_seq` integer NOT NULL,
	`published_at` text,
	`attempts` integer DEFAULT 0 NOT NULL,
	`last_error` text
);
