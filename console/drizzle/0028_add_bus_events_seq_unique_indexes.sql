CREATE UNIQUE INDEX `bus_events_global_seq_unique` ON `bus_events` (`global_seq`);
--> statement-breakpoint
CREATE UNIQUE INDEX `bus_events_task_seq_unique` ON `bus_events` (`task_id`, `task_seq`);
