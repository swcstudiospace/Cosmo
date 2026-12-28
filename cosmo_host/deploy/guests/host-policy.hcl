# Origin: wanda
# What the Cosmo host's token can do: find, dispatch and attach to guests in its own namespace. It
# cannot register or stop a job, so it cannot change what a guest is.
namespace "cosmo-guest" {
  capabilities = ["list-jobs", "read-job", "dispatch-job", "alloc-exec"]
}
