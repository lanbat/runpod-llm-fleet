Feature: Endpoint availability
  The chat-heretic endpoint scales to zero, so the first request may be a cold start.

  Scenario: Endpoint responds with content
    When I send "Reply with exactly: pong" to the chat endpoint
    Then the response contains non-empty content

  Scenario: Request completes within 15 minutes (warm or cold)
    When I send a chat request after the endpoint has been idle
    Then the request completes within 900 seconds
