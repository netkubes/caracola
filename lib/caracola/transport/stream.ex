defmodule Caracola.Transport.Stream do
  @moduledoc false
  # Framing for stream transports (TCP, TLS), shared by incoming and outgoing
  # connections. Splits the buffered data into SIP messages, answers RFC 5626
  # keepalives (CRLFCRLF ping, CRLF pong) and replies 400 to invalid requests.

  alias Caracola.{Parser, Serializer}
  alias Caracola.Transport.{Handler, Port}

  # Maximum size of a pending (incomplete) message
  @max_buffer 1_048_576

  # A lone CRLF is either a pong or the first half of a ping (RFC 5626 §4.4.1).
  # It is held this long; if the second CRLF does not arrive, it is a pong.
  @pong_delay 50

  @type send_fun :: (iodata() -> any())

  @doc """
  Processes received `data`. Returns the new buffer, or `{:close, reason}` if
  the connection must be closed.
  """
  @spec handle_data(binary(), binary(), Port.t(), send_fun()) ::
          {:ok, binary()} | {:close, term()}
  def handle_data(data, buffer, port, send_fun), do: process(buffer <> data, port, send_fun)

  @doc false
  # Keeps a timer only while the buffer is a lone CRLF. The connection
  # process sends itself `:crlf_pong` when it fires.
  def arm_pong("\r\n", nil), do: Process.send_after(self(), :crlf_pong, @pong_delay)
  def arm_pong("\r\n", timer), do: timer

  def arm_pong(_buffer, nil), do: nil

  def arm_pong(_buffer, timer) do
    Process.cancel_timer(timer)
    nil
  end

  @doc false
  # Called when `:crlf_pong` fires. A buffer that is still a lone CRLF is a pong.
  def flush_pong("\r\n") do
    send(self(), :keepalive_pong)
    ""
  end

  def flush_pong(buffer), do: buffer

  defp process("", _port, _send_fun), do: {:ok, ""}

  defp process("\r\n\r\n" <> rest, port, send_fun) do
    send_fun.("\r\n")
    process(rest, port, send_fun)
  end

  # A ping can arrive split across reads. Hold the incomplete prefix instead
  # of treating it as a pong (RFC 5626).
  defp process(bin, _port, _send_fun) when bin in ["\r", "\r\n", "\r\n\r"], do: {:ok, bin}

  # A pong is CRLF followed by something that does not continue a ping.
  # Notified to the connection process (see Caracola.Transport.Keepalive).
  defp process("\r\n" <> rest, port, send_fun) do
    send(self(), :keepalive_pong)
    process(rest, port, send_fun)
  end

  defp process(bin, port, send_fun) do
    case Parser.parse(bin, port.transport) do
      {:ok, msg, rest} ->
        Handler.dispatch(port, msg, byte_size(bin) - byte_size(rest))
        process(rest, port, send_fun)

      :partial when byte_size(bin) > @max_buffer ->
        {:close, :message_too_large}

      :partial ->
        {:ok, bin}

      {:error, error} ->
        with {:ok, reply} <- Serializer.error_response(error), do: send_fun.(reply)
        {:close, :invalid_message}
    end
  end
end
