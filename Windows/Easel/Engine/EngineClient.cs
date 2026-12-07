using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Dispatching;

namespace Easel.Engine;

public sealed class EngineException(string message) : Exception(message);

public sealed class EngineResult
{
    public required JsonElement Response;
    public byte[]? Payload;
}

/// The Swift engine (EaselCore.dll, built from Web/engine/swift/Sources/EaselBridge),
/// driven with the same JSON requests the web app sends its worker.
public sealed unsafe class EngineClient
{
    const string Library = "EaselCore";

    [DllImport(Library)] static extern int easel_call(byte* request, int requestLength, byte* input, int inputLength);
    [DllImport(Library)] static extern IntPtr easel_response_pointer();
    [DllImport(Library)] static extern int easel_response_length();
    [DllImport(Library)] static extern IntPtr easel_payload_pointer();
    [DllImport(Library)] static extern int easel_payload_length();
    [DllImport(Library)] static extern void easel_set_text_host(delegate* unmanaged<byte*, int, int> text, delegate* unmanaged<byte*, void> result);

    readonly BlockingCollection<Action> queue = new();
    readonly DispatcherQueue ui;

    public EngineClient(DispatcherQueue ui)
    {
        this.ui = ui;
        // Paintbrush recurses through layer groups and path operations.
        var thread = new Thread(Run, 256 * 1024 * 1024) { IsBackground = true, Name = "Easel engine" };
        thread.Start();
        queue.Add(() => easel_set_text_host(&TextHost.Text, &TextHost.Result));
    }

    void Run()
    {
        foreach (var work in queue.GetConsumingEnumerable()) work();
    }

    /// Runs one request; throws with the engine's message when it fails.
    public Task<EngineResult> Call(string op, JsonObject? arguments = null, byte[]? payload = null)
    {
        var request = arguments ?? new JsonObject();
        request["op"] = op;
        var json = Encoding.UTF8.GetBytes(request.ToJsonString());
        var completion = new TaskCompletionSource<EngineResult>();
        queue.Add(() =>
        {
            EngineResult? result = null;
            Exception? failure = null;
            try
            {
                result = Invoke(json, payload);
                if (!result.Response.GetProperty("ok").GetBoolean())
                    failure = new EngineException(result.Response.TryGetProperty("error", out var error) ? error.GetString() ?? "" : "");
            }
            catch (Exception error)
            {
                failure = error;
            }
            ui.TryEnqueue(() =>
            {
                if (failure != null) completion.SetException(failure);
                else completion.SetResult(result!);
            });
        });
        return completion.Task;
    }

    static EngineResult Invoke(byte[] request, byte[]? payload)
    {
        fixed (byte* requestPointer = request)
        fixed (byte* payloadPointer = payload)
        {
            easel_call(requestPointer, request.Length, payloadPointer, payload?.Length ?? 0);
        }
        var response = new byte[easel_response_length()];
        Marshal.Copy(easel_response_pointer(), response, 0, response.Length);
        using var document = JsonDocument.Parse(response);
        var result = new EngineResult { Response = document.RootElement.Clone() };
        var payloadLength = easel_payload_length();
        if (payloadLength > 0)
        {
            result.Payload = new byte[payloadLength];
            Marshal.Copy(easel_payload_pointer(), result.Payload, 0, payloadLength);
        }
        return result;
    }
}
