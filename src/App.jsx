import { useEffect, useState } from "react";

const starterQuestions = [
  "How do I create a new account?",
  "How can I change my password?",
  "Where can I manage my profile?",
  "How do I reach the support team?",
];

function randomizeQuestions(questions) {
  const randomizedQuestions = [...questions];

  for (let index = randomizedQuestions.length - 1; index > 0; index -= 1) {
    const randomIndex = Math.floor(Math.random() * (index + 1));
    [randomizedQuestions[index], randomizedQuestions[randomIndex]] = [
      randomizedQuestions[randomIndex],
      randomizedQuestions[index],
    ];
  }

  return randomizedQuestions;
}

function App() {
  const [question, setQuestion] = useState("");
  const [messages, setMessages] = useState([]);
  const [isLoading, setIsLoading] = useState(false);
  const [error, setError] = useState("");
  const [randomizedStarterQuestions] = useState(() =>
    randomizeQuestions(starterQuestions),
  );
  const [authStatus, setAuthStatus] = useState("loading");
  const [user, setUser] = useState(null);
  const [authError, setAuthError] = useState("");

  useEffect(() => {
    async function checkAuthentication() {
      try {
        const response = await fetch("/api/me");
        const data = await response.json();

        if (response.ok && data.authenticated) {
          setUser(data.user);
          setAuthStatus("authenticated");
          return;
        }

        setAuthStatus("unauthenticated");
      } catch {
        setAuthError("Unable to check your login status.");
        setAuthStatus("unauthenticated");
      }
    }

    const oauthError = new URLSearchParams(window.location.search).get(
      "auth_error",
    );
    const oauthErrorMessages = {
      oauth_failed: "Google sign-in failed. Please try again.",
      profile_unavailable:
        "Google did not provide the profile information required to sign in.",
      email_not_verified:
        "Please verify your Google email address before signing in.",
      database_unavailable:
        "The login database is unavailable. Please try again later.",
      account_inactive:
        "This account is inactive. Contact an administrator.",
      logout_failed:
        "Unable to log out securely. Please try again.",
    };

    if (oauthError) {
      setAuthError(oauthErrorMessages[oauthError] || "Google sign-in failed.");
    }

    checkAuthentication();
  }, []);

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

  if (authStatus === "loading") {
    return (
      <main className="app">
        <div className="auth-loading">Loading...</div>
      </main>
    );
  }

  if (authStatus === "unauthenticated") {
    return (
      <main className="app">
        <section className="login-card">
          <div className="login-icon" aria-hidden="true">
            HB
          </div>
          <h1>Sign in to Help Buddy</h1>
          <p>Use your Google account to start chatting.</p>
          {authError && <p className="auth-error">{authError}</p>}
          <a className="google-login-button" href="/api/auth/login">
            <span className="google-letter" aria-hidden="true">
              G
            </span>
            Continue with Google
          </a>
        </section>
      </main>
    );
  }

  return (
    <main className="app">
      <section className="chat-card">
        <header>
          <div className="status-dot" aria-hidden="true" />
          <div className="header-copy">
            <h1>Help Buddy</h1>
          </div>
          <div className="user-actions">
            <span>{user?.name || user?.email}</span>
            <a href="/api/auth/logout">Log out</a>
          </div>
        </header>

        <div className="messages" aria-live="polite">
          {messages.length === 0 && (
            <div className="welcome">
              <p>Hi! I’m Help Buddy.</p>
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

        {messages.length === 0 && (
          <div className="starter-questions">
            {randomizedStarterQuestions.map((starterQuestion) => (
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
        )}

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
