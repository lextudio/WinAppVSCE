using System.IO.Pipelines;
using System.Text;
using WinUiXaml.LanguageServer;

namespace WinUiXaml.LanguageServer.Tests;

public sealed class ServerHostTests
{
    [Fact]
    public async Task ServesAnyPairOfStreamsUntilTheClientExits()
    {
        var input = new Pipe();
        var output = new MemoryStream();
        var folder = new Uri(Path.GetTempPath()).AbsoluteUri;

        var running = ServerHost.RunAsync(input.Reader.AsStream(), output, ["--framework", "wpf"]);
        foreach (var message in new[]
        {
            $$$"""{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":"{{{folder}}}"}}""",
            """{"jsonrpc":"2.0","id":2,"method":"shutdown"}""",
            """{"jsonrpc":"2.0","method":"exit"}""",
        })
        {
            await input.Writer.WriteAsync(Encoding.UTF8.GetBytes($"Content-Length: {Encoding.UTF8.GetByteCount(message)}\r\n\r\n{message}"));
        }

        Assert.Equal(0, await running.WaitAsync(TimeSpan.FromSeconds(15)));
        Assert.Contains("\"completionProvider\"", Encoding.UTF8.GetString(output.ToArray()));
    }
}
