defmodule CosmoHost.PrivateFile do
  @moduledoc """
  Replace a file whole, readable by its owner only. The temporary file has a
  name of its own and must not exist yet, so a planted link is not followed.
  """

  @spec write(Path.t(), iodata()) :: :ok | {:error, File.posix()}
  def write(path, content) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    temp = path <> "." <> suffix <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(temp, "", [:exclusive]),
         :ok <- File.chmod(temp, 0o600),
         :ok <- File.write(temp, content),
         :ok <- File.rename(temp, path) do
      :ok
    else
      {:error, reason} ->
        _ = File.rm(temp)
        {:error, reason}
    end
  end
end
