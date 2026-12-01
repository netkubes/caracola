defmodule Caracola.Test.Raw do
  @moduledoc false
  # UDP peers that speak just enough SIP to answer one transaction.

  def open! do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)
    {socket, port}
  end

  def recv!(socket, timeout \\ 2000) do
    {:ok, {ip, port, packet}} = :gen_udp.recv(socket, 0, timeout)
    {ip, port, packet}
  end

  def send!(socket, ip, port, packet), do: :ok = :gen_udp.send(socket, ip, port, packet)

  def request(method, uri, headers) do
    lines = ["#{method} #{uri} SIP/2.0" | headers] ++ ["Content-Length: 0", ""]
    Enum.join(lines, "\r\n") <> "\r\n"
  end

  # A response that copies the top Via, From, To, Call-ID and CSeq.
  # `extra` are header lines without the line ending ("Contact: <sip:a>").
  def response(request, code, reason, extra \\ []) do
    headers = headers(request)
    to = Map.fetch!(headers, "to")
    to = if Regex.match?(~r/;tag=/i, to), do: to, else: to <> ";tag=raw"

    lines =
      [
        "SIP/2.0 #{code} #{reason}",
        "Via: #{Map.fetch!(headers, "via")}",
        "From: #{Map.fetch!(headers, "from")}",
        "To: #{to}",
        "Call-ID: #{Map.fetch!(headers, "call-id")}",
        "CSeq: #{Map.fetch!(headers, "cseq")}"
      ] ++ extra ++ ["Content-Length: 0", ""]

    Enum.join(lines, "\r\n") <> "\r\n"
  end

  def headers(packet) do
    packet
    |> String.split("\r\n")
    |> Enum.drop(1)
    |> Enum.take_while(&(&1 != ""))
    |> Enum.reduce(%{}, fn line, acc ->
      case String.split(line, ":", parts: 2) do
        [name, value] -> Map.put_new(acc, String.downcase(name), String.trim(value))
        _ -> acc
      end
    end)
  end

  # Answers every request with `code` until the socket times out.
  # ACKs are not answered. Each datagram is sent to `parent` as `{:peer, tag, packet}`.
  def answer(socket, tag, code, reason, parent, extra \\ []) do
    spawn(fn -> answer_loop(socket, tag, code, reason, parent, extra) end)
  end

  defp answer_loop(socket, tag, code, reason, parent, extra) do
    case :gen_udp.recv(socket, 0, 2000) do
      {:ok, {ip, port, packet}} ->
        send(parent, {:peer, tag, packet})

        if not String.starts_with?(packet, "ACK") do
          send!(socket, ip, port, response(packet, code, reason, extra))
        end

        answer_loop(socket, tag, code, reason, parent, extra)

      {:error, _} ->
        :ok
    end
  end
end
