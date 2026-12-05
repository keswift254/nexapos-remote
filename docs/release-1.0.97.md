# NexaPOS 1.0.97

**Choose how each account signs in: a PIN or a password.** Wherever a sign-in is set - the first set-up, adding or
editing a user in Users, and support recovery - there is now a choice:

- **PIN**: 4 to 8 digits, typed on a number pad. Quick at the till. An easy one such as 1234, 4321 or 0000 (the same
  digit throughout, or a straight run) is refused.
- **Password**: at least 8 characters with at least one letter (letters, numbers and symbols). Much harder to guess.
  One of the most common passwords ("password1", "admin123", ...) or one containing the username is refused.

Why it matters: every till of a shop keeps a protected copy of each account's sign-in so that people can sign in while
the shop is offline, and the obvious ones are the first anyone holding a till would try. A password is the safer choice
for an administrator, who can give refunds and change the shop's settings.

Existing sign-ins keep working until they are changed. The line under the field says what is accepted, and the message
says what to change.
