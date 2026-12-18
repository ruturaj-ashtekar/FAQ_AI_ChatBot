import { useRef, useState } from "react";

const starterQuestions = [
  "How do I reset my password?",
  "How can I update my account details?",
  "Where can I find my invoices?",
  "How do I contact customer support?",
];

function App() {
  const [question, setQuestion] = useState("");
  const [messages, setMessages] = useState([]);
  const [isLoading, setIsLoading] = useState(false);
  const [error, setError] = useState("");
  const sessionIdRef = useRef(null);

  if (!sessionIdRef.current) {
    sessionIdRef.current = crypto.randomUUID();
  }

  async function askQuestion(rawQuestion) {
    const trimmedQuestion = rawQuestion.trim();

    if (!trimmedQuestion || isLoading) {
      return;
    }

    setMessages((current) => [
      ...current,
      { role: "user", text: trimmedQuestion },
    ]);
    setQuestion("");
    setError("");
    setIsLoading(true);

    try {
      const response = await fetch("/api/chat", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          question: trimmedQuestion,
          session_id: sessionIdRef.current,
        }),
      });
      const data = await response.json();

      if (!response.ok) {
        throw new Error(data.error || "Unable to get a response.");
      }

      setMessages((current) => [
        ...current,
        { role: "assistant", text: data.answer },
      ]);
    } catch (requestError) {
      setError(requestError.message);
    } finally {
      setIsLoading(false);
    }
  }

  function handleSubmit(event) {
    event.preventDefault();
    askQuestion(question);
  }

  return (
    <main className="app">
      <section className="chat-card">
        <header>
          <div className="status-dot" aria-hidden="true" />
          <div>
            <h1>Help Buddy</h1>
            <p>Ask a question and get an answer from the local model.</p>
          </div>
        </header>

        <div className="messages" aria-live="polite">
          {messages.length === 0 && (
            <div className="welcome">
              <p>Hi! I’m Help Buddy. Choose a question to get started:</p>
              <div className="starter-questions">
                {starterQuestions.map((starterQuestion) => (
                  <button
                    type="button"
                    key={starterQuestion}
                    onClick={() => askQuestion(starterQuestion)}
                    disabled={isLoading}
                  >
                    {starterQuestion}
                  </button>
                ))}
              </div>
            </div>
          )}
          {messages.map((message, index) => (
            <article className={`message ${message.role}`} key={index}>
              <span>{message.role === "user" ? "You" : "Help Buddy"}</span>
              <p>{message.text}</p>
            </article>
          ))}
          {isLoading && (
            <article className="message assistant">
              <span>Help Buddy</span>
              <p className="thinking">Thinking...</p>
            </article>
          )}
        </div>

        {error && <p className="error">{error}</p>}

        <form onSubmit={handleSubmit}>
          <label htmlFor="question">Your question</label>
          <div className="input-row">
            <input
              id="question"
              value={question}
              onChange={(event) => setQuestion(event.target.value)}
              placeholder="Type your question..."
              autoFocus
            />
            <button type="submit" disabled={isLoading || !question.trim()}>
              {isLoading ? "Sending..." : "Ask"}
            </button>
          </div>
        </form>
      </section>
    </main>
  );
}

export default App;
