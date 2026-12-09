using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using Microsoft.TeamFoundation;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using MigrationTools.Clients;
using MigrationTools.Endpoints;
using MigrationTools.Exceptions;

namespace MigrationTools.Endpoints.Tests
{
    [TestClass]
    public class TfsTeamProjectEndpointConnectRetryTests
    {
        private static readonly Uri Collection = new Uri("http://tfs.example:8080/tfs/DefaultCollection/");

        private static Exception Tf400324FromSocketTimeout() =>
            new TeamFoundationServiceUnavailableException("TF400324: Azure DevOps services are not available from server",
                new WebException("The operation has timed out", new SocketException((int)SocketError.TimedOut), WebExceptionStatus.Timeout, null));

        [TestMethod, TestCategory("L0")]
        public void IsTransientConnectFailure_NetworkFailures_AreTransient()
        {
            Assert.IsTrue(TfsTeamProjectEndpoint.IsTransientConnectFailure(new TimeoutException()));
            Assert.IsTrue(TfsTeamProjectEndpoint.IsTransientConnectFailure(new SocketException((int)SocketError.ConnectionRefused)));
            Assert.IsTrue(TfsTeamProjectEndpoint.IsTransientConnectFailure(new WebException("x", WebExceptionStatus.ConnectFailure)));
            Assert.IsTrue(TfsTeamProjectEndpoint.IsTransientConnectFailure(new WebException("x", WebExceptionStatus.NameResolutionFailure)));
            Assert.IsTrue(TfsTeamProjectEndpoint.IsTransientConnectFailure(new WebException("x", WebExceptionStatus.ConnectionClosed)));
            Assert.IsTrue(TfsTeamProjectEndpoint.IsTransientConnectFailure(new InvalidOperationException("wrapper", Tf400324FromSocketTimeout())));
        }

        [TestMethod, TestCategory("L0")]
        public void IsTransientConnectFailure_AuthAndOtherFailures_AreNot()
        {
            Assert.IsFalse(TfsTeamProjectEndpoint.IsTransientConnectFailure(new TeamFoundationServerUnauthorizedException("401")));
            Assert.IsFalse(TfsTeamProjectEndpoint.IsTransientConnectFailure(new ArgumentException("bad")));
            Assert.IsFalse(TfsTeamProjectEndpoint.IsTransientConnectFailure(new WebException("x", WebExceptionStatus.TrustFailure)));
            Assert.IsFalse(TfsTeamProjectEndpoint.IsTransientConnectFailure(new MigrationRunStoppedException("stop")));
        }

        [TestMethod, TestCategory("L0")]
        public void ConnectWithTransientRetry_TransientThenSuccess_RetriesWithGrowingWait()
        {
            int calls = 0;
            var waits = new List<TimeSpan>();
            var retries = new List<int>();
            var result = TfsTeamProjectEndpoint.ConnectWithTransientRetry(() =>
            {
                calls++;
                if (calls < 3) throw Tf400324FromSocketTimeout();
                return "connected";
            }, 3, TimeSpan.FromSeconds(5), (ex, attempt, wait) => retries.Add(attempt), waits.Add);

            Assert.AreEqual("connected", result);
            Assert.AreEqual(3, calls);
            CollectionAssert.AreEqual(new[] { 1, 2 }, retries);
            CollectionAssert.AreEqual(new[] { TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10) }, waits);
        }

        [TestMethod, TestCategory("L0")]
        public void ConnectWithTransientRetry_PersistentTimeout_StopsAfterRetriesAndThrowsLastFailure()
        {
            int calls = 0;
            var waits = new List<TimeSpan>();
            Assert.ThrowsExactly<TeamFoundationServiceUnavailableException>(() =>
                TfsTeamProjectEndpoint.ConnectWithTransientRetry<string>(() => { calls++; throw Tf400324FromSocketTimeout(); },
                    3, TimeSpan.FromSeconds(5), (ex, attempt, wait) => { }, waits.Add));

            Assert.AreEqual(4, calls);
            CollectionAssert.AreEqual(new[] { TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(15) }, waits);
        }

        [TestMethod, TestCategory("L0")]
        public void ConnectWithTransientRetry_Unauthorized_IsNotRetried()
        {
            int calls = 0;
            Assert.ThrowsExactly<TeamFoundationServerUnauthorizedException>(() =>
                TfsTeamProjectEndpoint.ConnectWithTransientRetry<string>(() => { calls++; throw new TeamFoundationServerUnauthorizedException("401"); },
                    3, TimeSpan.FromSeconds(5), (ex, attempt, wait) => Assert.Fail("a 401 must not be retried"), _ => { }));
            Assert.AreEqual(1, calls);
        }

        [TestMethod, TestCategory("L0")]
        public void ConnectWithTransientRetry_OtherFailure_IsNotRetried()
        {
            int calls = 0;
            Assert.ThrowsExactly<ArgumentException>(() =>
                TfsTeamProjectEndpoint.ConnectWithTransientRetry<string>(() => { calls++; throw new ArgumentException("bad"); },
                    3, TimeSpan.FromSeconds(5), (ex, attempt, wait) => Assert.Fail("must not retry"), _ => { }));
            Assert.AreEqual(1, calls);
        }

        [TestMethod, TestCategory("L0")]
        public void ConnectWithTransientRetry_ZeroRetries_TriesOnce()
        {
            int calls = 0;
            Assert.ThrowsExactly<TimeoutException>(() =>
                TfsTeamProjectEndpoint.ConnectWithTransientRetry<string>(() => { calls++; throw new TimeoutException(); },
                    0, TimeSpan.FromSeconds(5), (ex, attempt, wait) => Assert.Fail("retry is off"), _ => { }));
            Assert.AreEqual(1, calls);
        }

        [TestMethod, TestCategory("L0")]
        public void ConnectFailureMessage_Timeout_NamesCauseAndAttemptsNotCredentials()
        {
            var message = TfsTeamProjectEndpoint.ConnectFailureMessage(Tf400324FromSocketTimeout(), Collection, 4);

            StringAssert.Contains(message, Collection.ToString());
            StringAssert.Contains(message, "after 4 attempt(s)");
            StringAssert.Contains(message, "TimedOut");
            StringAssert.Contains(message, "TF400324");
            Assert.IsFalse(message.Contains("credentials", StringComparison.OrdinalIgnoreCase), message);
        }

        [TestMethod, TestCategory("L0")]
        public void ConnectFailureMessage_OtherFailure_GivesRealMessageNotCredentials()
        {
            var message = TfsTeamProjectEndpoint.ConnectFailureMessage(new InvalidOperationException("TF31002: something else"), Collection, 1);

            StringAssert.Contains(message, "TF31002: something else");
            Assert.IsFalse(message.Contains("credentials", StringComparison.OrdinalIgnoreCase), message);
        }

        [TestMethod, TestCategory("L0")]
        public void Options_Defaults_AreThreeRetriesFiveSeconds()
        {
            var options = new TfsTeamProjectEndpointOptions();
            Assert.AreEqual(3, options.ConnectRetries);
            Assert.AreEqual(5, options.ConnectRetryDelaySeconds);
        }
    }
}
