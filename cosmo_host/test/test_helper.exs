# Live tests need a server set up for them and are run by name.
ExUnit.start(exclude: [:guests_live, :lsp_live])
