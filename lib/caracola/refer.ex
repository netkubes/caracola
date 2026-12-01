defmodule Caracola.Refer do
  @moduledoc """
  REFER (RFC 3515, call transfer). Equivalent to NkSIP's `nksip_refer`.

  ```
  defmodule MyUA do
    use Malla.Service, plugins: [Caracola.Refer], sip: [listen: "sip:all:5060"]

    defcb sip_refer(_refer_to, _req, _call), do: true
  end
  ```

  REFER requests are sent with `Caracola.UAC.refer/3` and the
  `{:refer_to, uri}` option, out of a dialog or in one. The `:subscription`
  meta of the response is the implicit subscription, which gets NOTIFYs with
  the progress of the referred request as `message/sipfrag` bodies.

  When a REFER arrives, the plugin calls `sip_refer/3`. If it returns
  `true` the REFER is accepted (202) and the referred request is sent.
  `method` on the Refer-To — a header parameter, a URI parameter or a URI
  header — selects the method. Without it the request is an INVITE, sent
  with `:auto_2xx_ack`. The Call-ID is `"caracola_refer_" <> call_id`.
  Each response is notified to the referrer, and the subscription is
  terminated with the final one. If the request fails before a transaction
  exists, the subscription is terminated with a `message/sipfrag` 503.
  `false` (the default) rejects the REFER with 403.

  The referrer is told about the subscription with
  `sip_refer_update(subscription, status, call)`, where `status` is `:init`,
  `:active`, `:middle_timer`, `{:notify, sipfrag}` for each NOTIFY or
  `:terminated`.

  Any request (not only an INVITE) can report to a REFER subscription with
  the `{:refer_subscription, handle}` option of `Caracola.UAC`.
  """

  use Malla.Plugin, plugin_deps: [Caracola]

  require Logger

  alias Caracola.{Message, Serializer, Subscription, UAC, URI}

  @impl true
  def plugin_config(_srv_id, config),
    do: {:ok, Caracola.Config.add_values(config, :allow, ["REFER"])}

  ## ===================================================================
  ## Callbacks
  ## ===================================================================

  defcb sip_refer(_refer_to, _req, _call), do: false

  defcb sip_refer_update(_subscription, _status, _call), do: :ok

  defcb sip_refer(req, call), do: {:reply, process(req, call)}

  # NOTIFYs and changes of REFER subscriptions go to sip_refer_update/3
  defcb caracola_callback(:sip_notify, [req, call]) do
    if refer?(req.event) do
      update(Subscription.handle_of(req), {:notify, req.body}, call)
      {:done, {:reply, :ok}}
    else
      :cont
    end
  end

  def caracola_callback(
        :sip_dialog_update,
        [{:subscription_status, status, %Subscription{event: event} = subs}, _dialog, call]
      ) do
    if refer?(event) do
      status =
        case status do
          {:terminated, _} -> :terminated
          {:terminated, _, _} -> :terminated
          status -> status
        end

      update(Subscription.handle(subs), status, call)
    end

    :cont
  end

  def caracola_callback(_fun, _args), do: :cont

  ## ===================================================================
  ## Internal
  ## ===================================================================

  defp process(req, call) do
    with [value] <- Message.header(req, "refer-to"),
         {:ok, [refer_to]} <- URI.parse(value) do
      if call.service.sip_refer(%{refer_to | ext_params: []}, req, call) == true do
        send_referred(refer_to, req, call)
        :accepted
      else
        :forbidden
      end
    else
      _ -> :invalid_request
    end
  end

  # `method` is a header parameter (`<sip:a@b>;method=OPTIONS`), a URI
  # parameter or a URI header. It is removed before the request is sent, so
  # it is neither the Request-URI nor a Method header. The header parameter
  # wins when more than one is present. Method names are case-sensitive.
  defp send_referred(%URI{} = refer_to, req, call) do
    {method, target} = take_method(refer_to)
    subs = Subscription.handle_of(req)
    opts = refer_opts(method, call.call_id, subs)

    # An `{:error, _}` means no transaction was created, so nothing will
    # notify the referrer. A later send failure still returns `{:async, _}`
    # and `Caracola.Call.UAC` sends the sipfrag; notifying here too would
    # send a second 503.
    spawn(fn ->
      case UAC.request(call.service, method, target, opts) do
        {:error, _} -> failure_notify(subs)
        _ -> :ok
      end
    end)
  end

  defp refer_opts(:invite, call_id, subs) do
    [:async, :auto_2xx_ack, call_id: refer_call_id(call_id), refer_subscription: subs]
  end

  defp refer_opts(_method, call_id, subs) do
    [:async, call_id: refer_call_id(call_id), refer_subscription: subs]
  end

  defp refer_call_id(call_id), do: "caracola_refer_" <> call_id

  defp take_method(uri) do
    {ext, ext_params} = pop_method(uri.ext_params)
    {param, params} = pop_method(uri.params)
    {header, headers} = pop_method(uri.headers)
    value = ext || param || header

    method = if is_binary(value), do: Message.to_method(value), else: :invite
    {method, %{uri | ext_params: ext_params, params: params, headers: headers}}
  end

  defp pop_method(list) do
    {taken, rest} =
      Enum.split_with(list, fn {key, _} -> Caracola.Util.ascii_downcase(key) == "method" end)

    case taken do
      [{_, value} | _] when is_binary(value) and value != "" -> {value, rest}
      _ -> {nil, rest}
    end
  end

  # The 202 that creates the subscription may still be in flight.
  defp failure_notify(nil), do: :ok
  defp failure_notify(subs), do: failure_notify(subs, 20)

  defp failure_notify(subs, left) do
    opts = [
      content_type: "message/sipfrag;version=2.0",
      body: "SIP/2.0 503 " <> Serializer.reason_phrase(503),
      subscription_state: {:terminated, :noresource}
    ]

    case UAC.notify(subs, opts) do
      {:error, reason} when reason in [:unknown_dialog, :unknown_subscription] and left > 0 ->
        Process.sleep(50)
        failure_notify(subs, left - 1)

      _ ->
        :ok
    end
  end

  defp update(subs, status, call) do
    call.service.sip_refer_update(subs, status, call)
  rescue
    error -> Logger.error("error calling sip_refer_update: " <> Exception.message(error))
  end

  defp refer?({type, _params}), do: Caracola.Util.ascii_downcase(type) == "refer"
  defp refer?(_event), do: false
end
