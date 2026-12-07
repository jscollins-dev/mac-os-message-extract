#!/usr/bin/env python3
"""Write a synthetic Messages database for README screenshots.

Every person, phone number and message here is invented. Phone numbers use
the 555-01xx range reserved for fiction and emails use example.com, so none
can match a real contact.

Usage: make_demo_db.py OUT_DIR
Writes OUT_DIR/chat.db and OUT_DIR/names.json (handle -> display name).
"""
import json
import os
import sqlite3
import sys
from datetime import datetime, timedelta, timezone

APPLE_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)

# handle -> display name. One handle is left out of names.json on purpose so
# the sidebar shows what an unmatched number looks like.
PEOPLE = {
    "+15550100142": "Maya Okafor",
    "+15550100187": "Dad",
    "sam.rivera@example.com": "Sam Rivera",
    "+15550100133": "Priya Shah",
    "+15550100176": "Theo Lindqvist",
    "+15550100119": None,  # unknown number
}

ME = None  # sender value meaning "sent by me"

# Day 1 is 2026-12-01; day 0 is the day before, and so on (Pacific time).
def at(day, hour, minute):
    local = timezone(timedelta(hours=-8))
    return datetime(2026, 12, 1, hour, minute, tzinfo=local) + timedelta(days=day - 1)


def apple_ns(dt):
    return int((dt - APPLE_EPOCH).total_seconds() * 1_000_000_000)


# Conversations: (key, [handles], group name or None, [(when, sender, text, extras)])
# sender is a handle, or ME. extras may hold "react" (type, by) or "attachment".
MAYA = "+15550100142"
DAD = "+15550100187"
SAM = "sam.rivera@example.com"
PRIYA = "+15550100133"
THEO = "+15550100176"
UNKNOWN = "+15550100119"

conversations = [
    ("maya", [MAYA], None, [
        (at(-2, 18, 4), MAYA, "ok I finally booked the cabin for the 19th 🎉"),
        (at(-2, 18, 5), ME, "No way, the one with the wood stove?"),
        (at(-2, 18, 5), MAYA, "the one with the wood stove AND the hot tub", {"react": (2000, ME)}),
        (at(-2, 18, 7), ME, "Okay I'm in. What do I owe you"),
        (at(-2, 18, 9), MAYA, "$210 each for three nights. venmo whenever"),
        (at(-2, 18, 12), ME, "Sent. Do we need chains for the pass?"),
        (at(-2, 18, 14), MAYA, "probably. forecast says snow starting thursday night"),
        (at(-2, 18, 15), MAYA, "I'll borrow my brother's, he never uses them"),
        (at(-1, 9, 31), ME, "Morning. Thinking we leave Friday around 7 to beat traffic?"),
        (at(-1, 9, 40), MAYA, "7 is brutal but correct"),
        (at(-1, 9, 41), MAYA, "I'll bring coffee in the big thermos", {"react": (2001, ME)}),
        (at(-1, 12, 2), ME, "Grocery list started. Chili night one, pasta night two?"),
        (at(-1, 12, 6), MAYA, "yes and pancakes saturday morning, non negotiable"),
        (at(-1, 12, 7), ME, "Obviously"),
        (at(-1, 19, 48), MAYA, "here's the check-in info they sent", {"attachment": ("cabin-checkin.pdf", "application/pdf")}),
        (at(-1, 19, 49), MAYA, "door code is in there, wifi is apparently 'unreliable' lol"),
        (at(-1, 19, 52), ME, "Perfect, we're not going for the wifi"),
        (at(0, 8, 15), ME, "Did you ask Jordan if they want the extra room?"),
        (at(0, 8, 31), MAYA, "they're in! splits it four ways now so it's $158 each"),
        (at(0, 8, 32), MAYA, "I'll venmo you the difference back"),
        (at(0, 8, 33), ME, "Love that for my wallet", {"react": (2003, MAYA)}),
        (at(1, 7, 55), MAYA, "packing list: boots, headlamp, the good playing cards"),
        (at(1, 7, 58), ME, "Adding: board games, wool socks, the speaker"),
        (at(1, 8, 1), MAYA, "and the snowshoes if we're doing the lake trail"),
        (at(1, 8, 3), ME, "Lake trail is a must. Sunrise loop on Sunday?"),
        (at(1, 8, 4), MAYA, "if you're making coffee at 6am, sure"),
        (at(1, 8, 4), ME, "Deal ☕️"),
    ]),
    ("dad", [DAD], None, [
        (at(-3, 17, 20), DAD, "Did you get the package I sent?"),
        (at(-3, 17, 45), ME, "Yes! Thank you, the scarf is great"),
        (at(-3, 17, 46), DAD, "Your mother picked the color."),
        (at(0, 19, 2), DAD, "Call me this weekend when you have a minute"),
        (at(0, 19, 30), ME, "Will do. Sunday afternoon?"),
        (at(0, 19, 31), DAD, "Sunday works. Love you"),
    ]),
    ("climb", [SAM, PRIYA, THEO], "Climbing Crew", [
        (at(-1, 16, 0), SAM, "gym tonight at 7?"),
        (at(-1, 16, 3), PRIYA, "can't, work thing. thursday?"),
        (at(-1, 16, 4), THEO, "thursday works for me"),
        (at(-1, 16, 10), ME, "Thursday 7 it is"),
        (at(0, 18, 45), SAM, "new purple V4 on the cave wall, it's mean", {"react": (2004, PRIYA)}),
        (at(0, 18, 50), THEO, "I'll bring tape"),
        (at(1, 7, 30), PRIYA, "see you all tonight 💪"),
    ]),
    ("sam", [SAM], None, [
        (at(-4, 13, 12), SAM, "do you still have my belay device"),
        (at(-4, 13, 20), ME, "Yes, it's in my car. I'll bring it Thursday"),
        (at(-4, 13, 21), SAM, "legend"),
    ]),
    ("priya", [PRIYA], None, [
        (at(-5, 10, 0), PRIYA, "sending you the recipe from saturday"),
        (at(-5, 10, 2), PRIYA, "it's mostly just a lot of garlic"),
        (at(-5, 10, 5), ME, "My favorite kind of recipe"),
    ]),
    ("unknown", [UNKNOWN], None, [
        (at(-6, 11, 2), UNKNOWN, "Hi, this is the front desk at Pinecrest Dental confirming your appointment Tuesday at 10am. Reply C to confirm."),
        (at(-6, 11, 9), ME, "C"),
    ]),
]


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: make_demo_db.py OUT_DIR")
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, "chat.db")
    for suffix in ("", "-wal", "-shm"):
        if os.path.exists(path + suffix):
            os.remove(path + suffix)

    db = sqlite3.connect(path)
    db.executescript("""
        CREATE TABLE handle (rowid INTEGER PRIMARY KEY, id TEXT NOT NULL);
        CREATE TABLE chat (rowid INTEGER PRIMARY KEY, display_name TEXT);
        CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        CREATE TABLE message (
            rowid INTEGER PRIMARY KEY, date INTEGER, text TEXT, attributedBody BLOB,
            is_from_me INTEGER, service TEXT, cache_has_attachments INTEGER,
            handle_id INTEGER, guid TEXT, associated_message_guid TEXT,
            associated_message_type INTEGER
        );
        CREATE TABLE attachment (rowid INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT, transfer_name TEXT);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
    """)

    handle_ids = {}
    for i, handle in enumerate(PEOPLE, start=1):
        handle_ids[handle] = i
        db.execute("INSERT INTO handle(rowid, id) VALUES (?, ?)", (i, handle))

    message_id = 0
    attachment_id = 0
    for chat_id, (_, handles, name, messages) in enumerate(conversations, start=1):
        db.execute("INSERT INTO chat(rowid, display_name) VALUES (?, ?)", (chat_id, name))
        for handle in handles:
            db.execute("INSERT INTO chat_handle_join VALUES (?, ?)", (chat_id, handle_ids[handle]))
        for entry in messages:
            when, sender, text = entry[:3]
            extras = entry[3] if len(entry) > 3 else {}
            message_id += 1
            guid = f"demo-{message_id}"
            from_me = sender is ME
            handle_id = handle_ids[handles[0]] if from_me else handle_ids[sender]
            attachment = extras.get("attachment")
            db.execute(
                "INSERT INTO message VALUES (?,?,?,NULL,?,'iMessage',?,?,?,NULL,0)",
                (message_id, apple_ns(when), text, int(from_me), int(bool(attachment)), handle_id, guid),
            )
            db.execute("INSERT INTO chat_message_join VALUES (?, ?)", (chat_id, message_id))
            if attachment:
                attachment_id += 1
                filename, mime = attachment
                db.execute(
                    "INSERT INTO attachment VALUES (?,?,?,?)",
                    (attachment_id, f"~/Library/Messages/Attachments/demo/{filename}", mime, filename),
                )
                db.execute("INSERT INTO message_attachment_join VALUES (?, ?)", (message_id, attachment_id))
            if "react" in extras:
                kind, by = extras["react"]
                message_id += 1
                by_me = by is ME
                db.execute(
                    "INSERT INTO message VALUES (?,?,NULL,NULL,?,'iMessage',0,?,?,?,?)",
                    (message_id, apple_ns(when + timedelta(minutes=1)), int(by_me),
                     handle_ids[handles[0]] if by_me else handle_ids[by],
                     f"demo-{message_id}", f"p:0/{guid}", kind),
                )
                db.execute("INSERT INTO chat_message_join VALUES (?, ?)", (chat_id, message_id))

    db.commit()
    db.close()

    names = {handle: name for handle, name in PEOPLE.items() if name}
    with open(os.path.join(out, "names.json"), "w") as f:
        json.dump(names, f, indent=2)
    print(f"wrote {path} ({message_id} message rows, {len(conversations)} conversations)")


if __name__ == "__main__":
    main()
