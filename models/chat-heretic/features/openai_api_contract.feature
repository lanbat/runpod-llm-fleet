Feature: OpenAI API contract
  Scenario: Plain chat completion
    When I send "Reply with exactly: pong" with max_tokens 20
    Then choices[0].message.content is "pong"
    And usage.completion_tokens is present
