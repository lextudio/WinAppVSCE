using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using WinUiXaml.Workspace;
using Xunit;

namespace WinUiXaml.Workspace.Tests
{
    /// <summary>The command is static, so no other test may run MSBuild meanwhile.</summary>
    [CollectionDefinition(nameof(DotnetCommandTests), DisableParallelization = true)]
    [Collection(nameof(DotnetCommandTests))]
    public sealed class DotnetCommandTests : IDisposable
    {
        private static readonly TimeSpan Timeout = TimeSpan.FromMinutes(1);

        public void Dispose() => DotnetCommand.Run = null;

        private static ProcessStartInfo DotnetRuntimes() => new(MsBuildCli.DotnetPath!, "--list-runtimes")
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };

        [Fact]
        public void WithoutACommand_TheProgramIsStarted()
        {
            Assert.Null(DotnetCommand.Run);

            var result = MsBuildCli.RunProcess(DotnetRuntimes(), Timeout, CancellationToken.None);

            Assert.Equal(0, result.ExitCode);
            Assert.Contains("Microsoft.NETCore.App", result.StandardOutput);
        }

        [Fact]
        public void ACommand_GetsArgumentsAndFolder_AndItsAnswerIsReturned()
        {
            ProcessStartInfo? got = null;
            DotnetCommand.Run = (start, _) =>
            {
                got = start;
                return (3, "output", "error");
            };
            var startInfo = new ProcessStartInfo("no such program", new List<string> { "msbuild", "-getItem:Page" }) { WorkingDirectory = "folder" };

            var result = MsBuildCli.RunProcess(startInfo, Timeout, CancellationToken.None);

            Assert.Equal((3, "output", "error"), result);
            Assert.Equal(["msbuild", "-getItem:Page"], got!.ArgumentList);
            Assert.Equal("folder", got.WorkingDirectory);
        }

        [Fact]
        public void ACommand_IsCancelledWithTheLoad()
        {
            using var load = new CancellationTokenSource();
            DotnetCommand.Run = (_, cancelled) =>
            {
                load.Cancel();
                Assert.True(cancelled.IsCancellationRequested);
                return (0, "", "");
            };

            Assert.Throws<OperationCanceledException>(() => MsBuildCli.RunProcess(DotnetRuntimes(), Timeout, load.Token));
        }

        [Theory]
        [InlineData(false)]
        [InlineData(true)]
        public void ACommand_IsCancelledAfterTheTimeout(bool throws)
        {
            DotnetCommand.Run = (_, cancelled) =>
            {
                Assert.True(cancelled.WaitHandle.WaitOne(Timeout));
                if (throws)
                {
                    cancelled.ThrowIfCancellationRequested();
                }

                return (0, "", "");
            };

            var failure = Assert.Throws<MsBuildUnavailableException>(
                () => MsBuildCli.RunProcess(DotnetRuntimes(), TimeSpan.FromMilliseconds(50), CancellationToken.None));
            Assert.Contains("did not complete within", failure.Message);
        }
    }
}
