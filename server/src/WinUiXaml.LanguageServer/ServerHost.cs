using WinUiXaml.LanguageServer.Lsp;
using WinUiXaml.Workspace;

namespace WinUiXaml.LanguageServer;

/// <summary>Runs the server on any pair of streams: the program's console, or a stream of an application that loads this assembly because it cannot start programs.</summary>
public static class ServerHost
{
    /// <summary>Serves one client until it exits or <paramref name="input"/> ends.</summary>
    /// <param name="arguments">The program's command line.</param>
    /// <returns>The program's exit code.</returns>
    public static async Task<int> RunAsync(Stream input, Stream output, string[] arguments)
    {
        var connection = new JsonRpcConnection(input, output);
        using var resolver = new XamlProjectResolver(FrameworkProfileArguments.Parse(
            arguments,
            message => Console.Error.WriteLine($"[winui-xaml-ls] {message}")));
        var server = new XamlLanguageServer(connection, resolver);

        Console.Error.WriteLine("[winui-xaml-ls] ready");
        await connection.RunAsync().ConfigureAwait(false);
        Console.Error.WriteLine("[winui-xaml-ls] input closed; exiting");
        return server.ExitCode;
    }
}
