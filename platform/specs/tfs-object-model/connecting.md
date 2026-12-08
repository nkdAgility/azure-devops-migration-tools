# Connecting to a collection

The first use of a `TfsTeamProjectEndpoint` connects to its collection and authenticates, in every authentication mode
(`AccessToken`, `Windows`, `EntraId`, `Prompt`, default).

## What is retried

A network failure on that first connection is retried before the run stops:

- a timeout (`TimeoutException`, or a `WebException` with status `Timeout`);
- a socket failure (`SocketException`);
- a refused, dropped or unresolvable connection (`WebException` with status `ConnectFailure`, `ConnectionClosed` or
  `NameResolutionFailure`);
- the server reporting it is unavailable (`TeamFoundationServiceUnavailableException`, TF400324).

The failure is found anywhere in the inner exception chain, since TF400324 wraps the timeout that caused it.

The endpoint options set the bound:

| Option | Default | Meaning |
|---|---|---|
| `ConnectRetries` | 3 | Retries after the first attempt. 0 turns the retry off. |
| `ConnectRetryDelaySeconds` | 5 | Wait before retry n is n times this: 5, 10, 15 seconds by default. |

A negative value stops the run before connecting. Each retry is logged as a warning naming the cause, the wait and
the attempt number. Each failed connection is disposed before the next attempt.

## What is not retried

- A 401 (`TeamFoundationServerUnauthorizedException`). It stops the run with "check permissions and credentials".
  In `EntraId` mode the separate 401 retry with a new token (#3225) still applies inside each attempt; the two retries
  do not multiply, because a 401 leaves the network retry at once.
- Any other failure. It stops the run at once with its own message.
- Anything after the connection is up (work item reads and saves).

## The message when the run stops

| Cause | `MigrationRunStoppedException` message |
|---|---|
| 401 | `Unable to configure store: check permissions and credentials.` |
| Network failure, retries used up | `Unable to connect to {collection} after {n} attempt(s): {innermost cause} ({outer message})` |
| Anything else | `Unable to connect to {collection}: {message}` |

The original exception is kept as the inner exception. The exit code does not change.
