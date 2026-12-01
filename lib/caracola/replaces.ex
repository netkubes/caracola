defmodule Caracola.Replaces do
  @moduledoc """
  The Replaces header (RFC 3891): a new INVITE replaces an existing dialog,
  as in attended transfers and call pickup.

  ```
  defmodule MyUA do
    use Malla.Service,
      plugins: [Caracola.Replaces, Caracola.Refer],
      sip: [listen: "sip:all:5060"]
  end
  ```

  The plugin adds `replaces` to the Supported header. When a new INVITE
  with a Replaces header arrives, it looks for the replaced dialog (in any
  call of the service), and rejects the INVITE:

    * with 481 if there is no such dialog, or it is an early dialog this UA
      did not start;
    * with 486 if it has `early-only` and the dialog is confirmed;
    * with 603 if the dialog has already been hung up;
    * with 400 if the header is invalid;
    * with 403 unless the request comes from a party of that dialog, or
      `sip_replaces_authorize/3` returns `true`. Attended transfer and call
      pickup do that: the UA that sends the INVITE is not one of the
      parties.

  Otherwise `sip_invite/2` is called as usual (`replaced/1` returns the
  handle of the replaced dialog), and once the new dialog is confirmed
  (its ACK is received), the replaced one is ended: with a BYE if it was
  confirmed, or a CANCEL if it was an early dialog this UA started.

  To replace a dialog of another UA, send an INVITE with the header of
  `header/1`, or, for an attended transfer, a REFER with the Refer-To of
  `refer_to/2`:

  ```
  # A is talking to B (dialog_b) and to C (dialog_c), and transfers B to C
  {:ok, refer_to} = Caracola.Replaces.refer_to("sip:c@example.com", dialog_c)
  Caracola.UAC.refer(dialog_b, refer_to: refer_to)
  ```
  """

  use Malla.Plugin, plugin_deps: [Caracola]

  require Logger

  alias Caracola.{Call, Dialog, Message, UAC, URI}
  alias Caracola.Dialog.{Invite, Ref}

  @impl true
  def plugin_config(_srv_id, config),
    do: {:ok, Caracola.Config.add_values(config, :supported, ["replaces"])}

  ## ===================================================================
  ## API
  ## ===================================================================

  @doc """
  The value of a Replaces header for a dialog of this UA, to be sent to its
  remote party or to a third UA (the tags as seen by the remote party).
  """
  @spec header(Dialog.handle()) :: {:ok, String.t()} | {:error, term()}
  def header(dialog), do: Ref.value(dialog)

  @doc """
  The Refer-To of an attended transfer: `uri` (the remote party of
  `dialog`) with a Replaces header for `dialog`.
  """
  @spec refer_to(String.t(), Dialog.handle()) :: {:ok, String.t()} | {:error, term()}
  def refer_to(uri, dialog), do: Ref.refer_to(uri, "Replaces", dialog)

  @doc """
  The handle of the dialog a received INVITE replaces (`nil` if it has no
  valid Replaces header).
  """
  @spec replaced(Message.t()) :: Dialog.handle() | nil
  def replaced(%Message{} = req), do: Ref.handle(req, "replaces")

  ## ===================================================================
  ## Callbacks
  ## ===================================================================

  defcb caracola_callback(:sip_invite, [req, call]) do
    case check(req, call) do
      :ok -> :cont
      {:error, reply} -> {:done, {:reply, reply}}
    end
  end

  # The replaced dialog is ended once the new one is confirmed
  def caracola_callback(:sip_dialog_update, [{:invite_status, :confirmed}, dialog, _call]) do
    with %Invite{class: :uas, request: %Message{} = req} <- dialog.invite,
         {:dialog, _, _, _} = replaced <- replaced(req) do
      spawn(fn -> hang_up(replaced) end)
    end

    :cont
  end

  def caracola_callback(_fun, _args), do: :cont

  ## ===================================================================
  ## Internal
  ## ===================================================================

  defp check(%Message{to_tag: nil} = req, call) do
    case Ref.parse(req, "replaces") do
      :none ->
        :ok

      :error ->
        {:error, {:invalid_request, "Invalid Replaces"}}

      {:ok, call_id, id, params} ->
        call_id
        |> Ref.find(id, call)
        |> check_dialog(List.keymember?(params, "early-only", 0), req, call)
    end
  end

  defp check(_req, _call), do: :ok

  defp check_dialog(%Dialog{invite: %Invite{status: status}} = dialog, early_only?, req, call) do
    cond do
      status == :bye -> {:error, :decline}
      status == :proceeding_uas -> {:error, :no_transaction}
      status == :proceeding_uac -> authorize(dialog, req, call)
      early_only? -> {:error, :busy}
      true -> authorize(dialog, req, call)
    end
  end

  defp check_dialog(_dialog, _early_only?, _req, _call), do: {:error, :no_transaction}

  # RFC 3891 leaves the authorization to the application. The default allows
  # only the parties of the dialog. Attended transfer is a third party, so
  # the service returns true from sip_replaces_authorize/3.
  defp authorize(%Dialog{} = dialog, %Message{} = req, call) do
    allowed =
      if function_exported?(call.service, :sip_replaces_authorize, 3) do
        case Call.callback(call, :sip_replaces_authorize, [dialog, req, call]) do
          true -> true
          false -> false
          _ -> party?(dialog, req)
        end
      else
        party?(dialog, req)
      end

    if allowed, do: :ok, else: {:error, :forbidden}
  end

  defp party?(%Dialog{local_uri: local, remote_uri: remote}, %Message{from: from}),
    do: same_party?(from, local) or same_party?(from, remote)

  defp same_party?(%URI{scheme: scheme, user: user, domain: domain}, %URI{
         scheme: scheme,
         user: user,
         domain: domain
       }),
       do: true

  defp same_party?(_, _), do: false

  defp hang_up({:dialog, service, call_id, _} = replaced) do
    case Dialog.get(replaced) do
      {:ok, %Dialog{invite: %Invite{status: :proceeding_uac, request: req}}} ->
        UAC.cancel({service, call_id, req.id})

      {:ok, %Dialog{invite: %Invite{status: status}}} when status != :bye ->
        UAC.bye(replaced)

      _ ->
        :ok
    end
  rescue
    error -> Logger.warning("could not end replaced dialog: " <> Exception.message(error))
  end
end
