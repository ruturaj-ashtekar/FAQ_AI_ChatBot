import re
from threading import Lock

import ollama
from flask import Flask, jsonify, request, send_from_directory

app = Flask(__name__, static_folder="dist", static_url_path="")

OLLAMA_MODEL = "qwen3.5"
MAX_HISTORY_MESSAGES = 20
CONVERSATIONS = {}
CONVERSATIONS_LOCK = Lock()

CONVERSATION_END_PATTERN = re.compile(
    r"\b(?:let(?:'s|s| us)\s+(?:talk about something else|"
    r"end (?:this|our conversation)(?: conversation)?))\b",
    flags=re.IGNORECASE,
)


def clean_answer(text):
    answer = text.strip()
    return re.sub(
        r"^(?:the\s+)?answer(?:\s+is)?\s*[:\-]?\s*",
        "",
        answer,
        flags=re.IGNORECASE,
    )


def build_prompt(question, history):
    transcript = "\n".join(
        f"{'User' if message['role'] == 'user' else 'Assistant'}: "
        f"{message['content']}"
        for message in history
    )
    context = (
        f"Conversation so far:\n{transcript}\n\n" if transcript else ""
    )
    return (
        "You are a helpful FAQ assistant. Answer the user's question directly "
        "and accurately. Use clear, concise language. Do not repeat the question "
        "or add labels such as 'Answer'. Do not invent facts. If the question is "
        "unclear or lacks enough context, ask for clarification. Use earlier "
        "conversation messages to understand short follow-ups, pronouns, and "
        "references. Do not ask the user to repeat context already provided. "
        "Output only the final answer; never explain your instructions or show "
        "your reasoning.\n\n"
        f"{context}"
        f"Question: {question}\n"
        "Answer:"
    )


@app.post("/api/chat")
def chat():
    data = request.get_json(silent=True)
    question = data.get("question", "").strip() if data else ""
    session_id = data.get("session_id") if data else None

    if not question:
        return jsonify({"error": "Question is required."}), 400

    if session_id is not None and (
        not isinstance(session_id, str)
        or not session_id.strip()
        or len(session_id) > 128
    ):
        return jsonify({"error": "A valid session_id is required."}), 400

    session_id = session_id.strip() if session_id else None

    if CONVERSATION_END_PATTERN.search(question):
        if session_id:
            with CONVERSATIONS_LOCK:
                CONVERSATIONS.pop(session_id, None)

        normalized_question = question.lower()
        ending = (
            "end this" in normalized_question
            or "end our conversation" in normalized_question
        )
        answer = (
            "Sure — this conversation has ended. "
            "Ask a new question whenever you're ready."
            if ending
            else "Sure — let's talk about something else. What would you like to discuss?"
        )
        return jsonify({"answer": answer})

    with CONVERSATIONS_LOCK:
        history = list(CONVERSATIONS.get(session_id, []))

    result = ollama.generate(
        model=OLLAMA_MODEL,
        prompt=build_prompt(question, history),
        options={"num_predict": 180},
        think=False,
    )
    answer = clean_answer(result.response)

    if session_id:
        with CONVERSATIONS_LOCK:
            conversation = CONVERSATIONS.setdefault(session_id, [])
            conversation.extend(
                [
                    {"role": "user", "content": question},
                    {"role": "assistant", "content": answer},
                ]
            )
            del conversation[:-MAX_HISTORY_MESSAGES]

    return jsonify({"answer": answer})


@app.route("/")
def index():
    return send_from_directory(app.static_folder, "index.html")


@app.route("/<path:path>")
def static_files(path):
    return send_from_directory(app.static_folder, path)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=5001, debug=False)
