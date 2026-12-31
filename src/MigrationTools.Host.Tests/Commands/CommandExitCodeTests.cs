using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Host.Commands;
using MigrationTools.Host.Services;
using MigrationTools.Services;
using MigrationTools.Tests;
using Spectre.Console.Cli;
using Spectre.Console.Extensions.Hosting.Worker;

namespace MigrationTools.Host.Tests.Commands
{
    [TestClass]
    [DoNotParallelize]
    public class CommandExitCodeTests
    {
        private static readonly TimeSpan WorkerStoresResultLate = TimeSpan.FromMilliseconds(500);
        private static ActivityListener _listener;
        private int _savedExitCode;

        [ClassInitialize]
        public static void ListenToCommandActivities(TestContext _)
        {
            _listener = new ActivityListener
            {
                ShouldListenTo = source => source.Name == nameof(CommandExitCodeTests),
                Sample = (ref ActivityCreationOptions<ActivityContext> _) => ActivitySamplingResult.AllData,
            };
            ActivitySource.AddActivityListener(_listener);
        }

        [ClassCleanup]
        public static void StopListening() => _listener?.Dispose();

        [TestInitialize]
        public void SaveExitCode() => _savedExitCode = Environment.ExitCode;

        [TestCleanup]
        public void RestoreExitCode() => Environment.ExitCode = _savedExitCode;

        [TestMethod, TestCategory("L1")]
        public async Task FailedCommand_ExitsWithItsCode_WhenTheWorkerStoresTheResultAfterTheCommandReturns()
        {
            Assert.AreEqual(1, await RunThroughHostAsync(commandResult: 1));
        }

        [TestMethod, TestCategory("L1")]
        public async Task SuccessfulCommand_ExitsZero()
        {
            Environment.ExitCode = 7;
            Assert.AreEqual(0, await RunThroughHostAsync(commandResult: 0));
        }

        [TestMethod, TestCategory("L1")]
        public async Task CommandThatThrows_ExitsNonZero()
        {
            Assert.AreNotEqual(0, await RunThroughHostAsync(commandResult: null));
        }

        [TestMethod, TestCategory("L0")]
        public void NoCommandStopsTheHostItself()
        {
            var commandTypes = typeof(CommandBase<>).Assembly.GetTypes()
                .Where(t => t.Namespace == typeof(CommandBase<>).Namespace);
            var stoppers = commandTypes
                .SelectMany(t => t.GetMethods(System.Reflection.BindingFlags.DeclaredOnly | System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic))
                .Where(CallsStopApplication)
                .Select(m => $"{m.DeclaringType.FullName}.{m.Name}")
                .ToList();
            Assert.AreEqual(0, stoppers.Count, "These stop the host before SpectreConsoleWorker stores the exit code: " + string.Join(", ", stoppers));
        }

        private static bool CallsStopApplication(System.Reflection.MethodInfo method)
        {
            var il = method.GetMethodBody()?.GetILAsByteArray();
            if (il is null)
            {
                return false;
            }
            for (var i = 0; i + 4 < il.Length; i++)
            {
                if (il[i] != 0x28 && il[i] != 0x6F)
                {
                    continue;
                }
                try
                {
                    var called = method.Module.ResolveMethod(BitConverter.ToInt32(il, i + 1), method.DeclaringType.GetGenericArguments(), method.IsGenericMethod ? method.GetGenericArguments() : null);
                    if (called.Name == nameof(IHostApplicationLifetime.StopApplication))
                    {
                        return true;
                    }
                }
                catch (ArgumentException)
                {
                }
            }
            return false;
        }

        private static async Task<int> RunThroughHostAsync(int? commandResult)
        {
            using var host = Microsoft.Extensions.Hosting.Host.CreateDefaultBuilder()
                .ConfigureServices(services =>
                {
                    services.AddSingleton<ICommandApp>(sp => new SlowToReportCommandApp(
                        new FixedResultCommand(sp.GetRequiredService<IHostApplicationLifetime>(), sp, commandResult)));
                    services.AddHostedService<SpectreConsoleWorker>();
                })
                .Build();

            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            await host.RunAsync(timeout.Token);
            Assert.IsFalse(timeout.IsCancellationRequested, "The host did not stop by itself.");
            return Environment.ExitCode;
        }

        private sealed class SlowToReportCommandApp : ICommandApp
        {
            private readonly FixedResultCommand _command;

            public SlowToReportCommandApp(FixedResultCommand command) => _command = command;

            public void Configure(Action<IConfigurator> configuration) => throw new NotSupportedException();

            public int Run(IEnumerable<string> args) => RunAsync(args).GetAwaiter().GetResult();

            public async Task<int> RunAsync(IEnumerable<string> args)
            {
                var context = new CommandContext(Array.Empty<string>(), new NoRemainingArguments(), "exitcodetest", null);
                var result = await _command.ExecuteAsync(context, new CommandSettingsBase { skipVersionCheck = true, DisableTelemetry = false });
                await Task.Delay(WorkerStoresResultLate);
                return result;
            }
        }

        private sealed class NoRemainingArguments : IRemainingArguments
        {
            public ILookup<string, string> Parsed { get; } = Array.Empty<string>().ToLookup(x => x);
            public IReadOnlyList<string> Raw { get; } = Array.Empty<string>();
        }

        private sealed class FixedResultCommand : CommandBase<CommandSettingsBase>
        {
            private readonly int? _result;

            public FixedResultCommand(IHostApplicationLifetime lifetime, IServiceProvider services, int? result)
                : base(lifetime, services, new OfflineService(), new NoVersionInfo(), NullLogger<CommandBase<CommandSettingsBase>>.Instance,
                      new TelemetryLoggerMock(), new FixedVersion(), new ConfigurationBuilder().Build(), new ActivitySource(nameof(CommandExitCodeTests)))
            {
                _result = result;
            }

            internal override Task<int> ExecuteInternalAsync(CommandContext context, CommandSettingsBase settings)
            {
                if (_result is null)
                {
                    throw new InvalidOperationException("The command failed.");
                }
                return Task.FromResult(_result.Value);
            }
        }

        private sealed class OfflineService : IDetectOnlineService
        {
            public bool IsOnline() => false;
        }

        private sealed class NoVersionInfo : IDetectVersionService2
        {
            public Version AvailableVersion => null;
            public Version InstalledVersion => null;
            public Version RunningVersion => new Version(1, 0, 0);
            public bool IsPackageManagerInstalled => false;
            public bool IsPackageInstalled => false;
            public string PackageId => "test";
            public bool IsUpdateAvailable => false;
            public bool IsRunningInDebug => true;
            public bool IsNewLocalVersionAvailable => false;
        }

        private sealed class FixedVersion : IMigrationToolVersion
        {
            public (Version version, string PreReleaseLabel, string versionString) GetRunningVersion() => (new Version(1, 0, 0), "", "1.0.0");
        }
    }
}
