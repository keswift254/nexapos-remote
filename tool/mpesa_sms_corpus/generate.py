"""Writes the message corpus the app's M-Pesa reader (lib/domain/services/mpesa_sms.dart) is checked against.

The shop server's reader (publish-platform app/Services/MpesaSms.php) is the reference: every message here is read by it
(run_php.php), and test/domain/mpesa_sms_test.dart checks that the Dart copy reads each one the same. Run again whenever
either reader changes:

    python tool/mpesa_sms_corpus/generate.py > %TEMP%/corpus_in.json
    php tool/mpesa_sms_corpus/run_php.php <path to publish-platform>/app/Services/MpesaSms.php %TEMP%/corpus_in.json \
        > test/fixtures/mpesa_sms_corpus.json

The messages are the server's own test messages plus variations made from them with a fixed random seed (so the file only
changes when this script does): other codes, amounts, names, numbers, dates and spacing, messages cut short, words
dropped or doubled, and messages that look like payments but are not.
"""

import json
import random
import sys

rng = random.Random(20261206)

# --- the server's own test messages (publish-platform tests/verify_mpesa_sms.php) --------------------------------------
BASE = [
    'UKH3R3ABCD Confirmed. Your account balance was: M-PESA Account : Ksh0.00 M-PESA Pochi Account : Ksh0.00 on 17/11/26 at 12:47 AM. Transaction cost, Ksh0.00. Buy & sell NSE shares NOW with ZIIDI Trader on https://saf.cx/gkMQq',
    'SJK1ABC2DE Confirmed. Ksh500.00 sent to JANE DOE 0712345678 on 17/11/26 at 12:47 PM. New M-PESA balance is Ksh1,500.00. Transaction cost, Ksh7.00.',
    'SJK1ABC2DE Confirmed. Ksh500.00 paid to NAIVAS. on 17/11/26 at 12:47 PM.New M-PESA balance is Ksh1,500.00.',
    'SJK1ABC2DE Confirmed.on 17/11/26 at 12:47 PMWithdraw Ksh500.00 from 123456 - AGENT New M-PESA balance is Ksh1,500.00.',
    'Your parcel was received. Thank you.',
    'DELIVERED Confirmed. Your order was received from the shop.',
    '1234567890 Confirmed. You have received Ksh500.00 from JOHN',
    '',
    '   ',
    'SJK1ABC2DE Confirmed. You have received Ksh500.00 from JOHN DOE. ' + 'x' * 1700,
    'Hello SJK1ABC2DE Confirmed. You have received Ksh500.00 from JOHN DOE',
    'SJK1ABC2DE Confirmed.You have received Ksh1,500.00 from JOHN DOE 0712345678 on 17/11/26 at 12:47 PM  New M-PESA balance is Ksh2,000.00. Transaction cost, Ksh0.00.',
    'SJK2TILL9X Confirmed. on 17/11/26 at 9:05 AM Ksh500.00 received from 254712345678 JOHN DOE. New Account balance is Ksh10,500.00. Transaction cost, Ksh2.50.',
    'SJK3PAYB7Q Confirmed. on 17/11/26 at 1:05 PM Ksh2,350.00 received from 254712345678 JANE WANJIKU. Account Number INV-1042 New Utility balance is Ksh12,350.00',
    'SJK4POCH1A Confirmed.You have received Ksh100.00 from JOHN DOE on 17/11/26 at 12:47 PM. New business balance is Ksh100.00.',
    'SJK4POCH1B Confirmed.You have\nreceived Ksh100.00 from JANE\nAKINYI on 2/11/26 at 6:38 PM New\nPochi balance is Ksh100.00. To access\nyour funds, Dial *334#,select Pochi la\nBiashara & Withdraw funds.',
    'SJK5MASK2B Confirmed.You have received Ksh70.00 from MARY A 0712***678 on 1/2/27 at 7:00 AM New M-PESA balance is Ksh70.00.',
    '  sjk6mess3c confirmed.\nYou have received\u00a0Ksh 1,000 from  PETER   OTIENO\r\n0722000111 on 17/11/26 at 12:47pm',
    'SJK7HALF4D Confirmed. You have received Ksh50.5 from A B',
    'SJK7HALF4D Confirmed. You have received Ksh0.01 from A B',
    'SJK7HALF4D Confirmed. You have received Ksh.1,250.00 from A B',
    'SJK8UNRD5E Confirmed. You have received money from JOHN DOE on 17/11/26 at 12:47 PM.',
    'SJK9LONG6F Confirmed. You have received Ksh10.00 from ' + 'A' * 300 + ' on 17/11/26 at 12:47 PM. ' + 'promo ' * 150,
    'UKJB430TS5 Confirmed.\nAmount: Ksh60.00.\nPaid to: MAMA MBOGA KUNDI\nTILL: 5678900\nFrom: NK_74\nDate: 2026-11-19 at 18:27:37.\n\nMPESA Jumbe! A public-friendly SMS you can display without exposing personal MPESA information.',
    'UKJB430TS6 Confirmed. Amount: Ksh1,250.50. Paid to: SHOP TILL: 123456 From: JOHN DOE 0712***678 Date: 19/11/26 at 6:27 PM. MPESA Jumbe!',
    'UKJB430TS7 Confirmed. Amount: KES 2,350.00. Paybill: 400200 Account: INV-1042 From: JW_12 Date: 19-11-2026 Time: 09:05:12',
    'UKJB430TS8 Confirmed. Amount: Ksh500.00. Paid to: SHOP. TILL: 123456. From: AB_01. Date: 19 Nov 2026 at 10:00.',
    'UKJB430TS9 Confirmed. Amount: sixty. Paid to: SHOP TILL: 123456 From: NK_74',
    'UKJB431TS5 Confirmed.\nAmount: Ksh60.00.\nPaid to: SHOP KUNDI\nTILL: 123456\nFrom: \nDate: 2026-11-19 at 18:27:37.\n\nMPESA Jumbe! A public-friendly SMS you can display without exposing personal MPESA information.',
    'UKJB431TS6 Confirmed.\r\nAmount: Ksh60.00.\r\nPaid to: SHOP KUNDI\r\nTILL: 123456\r\nFrom: NK_74\r\nDate: 2026-11-19 at 18:27:37.',
    'UKJB431TS1 Confirmed. Payment received. Amount: Ksh75.00. TILL: 123456 From: NK_74 Date: 2026-11-19 at 18:30:00.',
    'UKJB431TS2 Confirmed. Amount: Ksh60.00. Paid to: SHOP TILL: 123456 Date: 2026-11-19 at 18:27:37.',
    'UKJB431TS3 Confirmed. Amount: Ksh60.00. From: NK_74 Date: 2026-11-19 at 18:27:37.',
    'UKJB431TS4 Confirmed. Paid to: SHOP TILL: 123456 From: NK_74 Ksh60.00',
    'UFAL477KQJ Confirmed. You sent: Ksh2,000.00. Received by: Petrol Station Till. TILL: 5678900. Your JumbeID: NK_74. Date: 2026-06-10 at 14:56:38.',
    'UFAL477KQK Confirmed. Amount: Ksh60.00. Paid to: SHOP TILL: 123456 From: NK_74. Your JumbeID: NK_74.',
    'UFAL477KQL Confirmed. You paid: Ksh60.00. Paid to: SHOP TILL: 123456 From: NK_74',
    'SJK1ABC2DF Confirmed. Ksh500.00 sent to JANE DOE 0712345678 on 17/11/26 at 12:47 PM. New M-PESA balance is Ksh1,500.00.',
    'SJK1ABC2DG Confirmed. Ksh500.00 sent to KPLC PREPAID for account 123 on 17/11/26 at 12:47 PM.',
    'Dear MAMA MBOGA T/A NEXAPOS, you have received Ksh. 200.00 from JOHN KAMAU MUSU for 01192012345649 on 11/15/2026 at 17:32:35. MPESA Ref. UKFQV1WVG3..',
    'Dear MAMA MBOGA T/A NEXAPOS, you have\nreceived Ksh. 1,250.50 from 2547***45678 JOHN KAMAU\nMUSU for 0119****5649 on 11/15/2026 at\n17:32:35. MPESA Ref. UKFQV1WVG4.. Thank you for banking with us.',
    'Dear MAMA MBOGA, you have received Ksh 75 from JANE for 01192012345649 on 11/15/2026. M-PESA Ref: UKFQV1WVG5',
    'Dear MAMA MBOGA, you have received Ksh. 300.00 from JANE WANJIKU on 11/15/2026 at 10:00:00. MPESA Ref. UKFQV1WVG9. Thank you for banking with us.',
    'Dear MAMA MBOGA, you have received Ksh. 200.00 from JOHN for 01192012345649 on 11/15/2026 at 17:32:35.',
    'Dear MAMA MBOGA, Ksh. 200.00 has been debited from 01192012345649 on 11/15/2026. MPESA Ref. UKFQV1WVG6',
    'Dear MAMA MBOGA, you have sent Ksh. 200.00 to JOHN on 11/15/2026. MPESA Ref. UKFQV1WVG7. You have received a bonus.',
    'Dear MAMA MBOGA, you have received Ksh. 200.00 from JOHN. MPESA Ref. RECEIVEDOK',
    'Dear MAMA MBOGA, you have received a new statement. MPESA Ref. UKFQV1WVG8',
    'Confirmed. KES. 1.00 from Jane Wanjiku received Ref. UKK3R41OJA on 20-11-2026 at 00:49. Thank you',
    'Confirmed. KES. 1,500.50 from JOHN\nKAMAU 2547***45678 received Ref.\nUKK3R41OJB on 20-11-2026 at 13:05. Thank you',
    'Confirmed. KES. 250.00 from JOHN K. KAMAU received Ref. UKK3R41OJE on 20-11-2026 at 13:05. Thank you',
    'Confirmed. KES. 500.00 sent to JOHN KAMAU Ref. UKK3R41OJC on 20-11-2026 at 13:05. Thank you',
    'Confirmed. KES. 500.00 from JOHN KAMAU received on 20-11-2026 at 13:05. Thank you',
    'Confirmed. KES. 500.00 from JOHN KAMAU received Ref. PAYMENTREF on 20-11-2026.',
    'Confirmed. Your KES. 500.00 refund Ref. UKK3R41OJD is on its way.',
]

SENDERS = ['+254 712 345 678', '+254712345678', '0712345678', '254712345678', '0712 345 678', '(0712) 345-678', '712345678',
           ' 0712.345.678 ', 'someone@icloud.com', 'MPESA', 'M-PESA', 'Equity Bank', 'Co-opBank', 'ABSA', 'KCB', 'Safaricom',
           '40404', '123456', 'MPESA 0712345678', '', '   ', '+', '123456789012345', '1234567890123456', '+1234567',
           '123\u00a0456\u00a07890', '0712/345/678', '07-12-34-56-78', 'A0712345678', 'MPESA@', '@', '0712345678\n',
           '\t0712345678', '254 7l2 345 678', '\u0660\u0667\u0661\u0662\u0663\u0664\u0665\u0666\u0667\u0668', '0712\u2007345\u2007678']

LETTERS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'
DIGITS = '0123456789'


def code(valid=True):
    if not valid:
        kind = rng.choice(['letters', 'digits', 'short', 'long', 'symbol'])
        if kind == 'letters':
            return ''.join(rng.choice(LETTERS) for _ in range(10))
        if kind == 'digits':
            return ''.join(rng.choice(DIGITS) for _ in range(10))
        if kind == 'short':
            return ''.join(rng.choice(LETTERS + DIGITS) for _ in range(7)) + '1A'[:0]
        if kind == 'long':
            return 'U' + ''.join(rng.choice(LETTERS + DIGITS) for _ in range(12)) + '1'
        return 'UKH3R3N!TU'
    n = rng.choice([8, 9, 10, 10, 10, 10, 11, 12])
    chars = [rng.choice(LETTERS + DIGITS) for _ in range(n)]
    chars[0] = rng.choice(LETTERS)
    chars[rng.randrange(1, n)] = rng.choice(DIGITS)
    out = ''.join(chars)
    return out.lower() if rng.random() < 0.1 else out


def amount():
    whole = rng.choice([0, 1, 5, 10, 60, 75, 99, 100, 250, 500, 999, 1000, 1500, 2350, 12000, 150000, 999999, 1234567])
    cents = rng.choice([None, 0, 5, 50, 1, 99])
    text = f'{whole:,}' if rng.random() < 0.7 else str(whole)
    if cents is not None:
        text += f'.{cents:02d}' if rng.random() < 0.8 else f'.{cents % 10}'
    return text


def money(prefix=None):
    p = prefix or rng.choice(['Ksh', 'Ksh', 'Ksh', 'KES', 'Ksh.', 'Ksh ', 'KES. ', 'Ksh. ', 'ksh', 'KSH'])
    return p + amount()


NAMES = ['JOHN DOE', 'JANE WANJIKU', 'PETER OTIENO', 'MARY A', 'A B', 'JOHN K. KAMAU', 'NK_74', 'JW_12', 'Jos\u00e9 \u00d1and\u00fa',
         'MAMA MBOGA', '\u0410\u0445\u043c\u0435\u0434', 'O\'BRIEN', 'ANN-MARIE W', 'K', 'MWANGI MWANGI MWANGI MWANGI', 'Zainab Ali 2nd', 'X \u00c6 A-12']


def name():
    return rng.choice(NAMES)


def phone():
    return rng.choice(['0712345678', '254712345678', '+254712345678', '0712***678', '2547***45678', '07XXXXX678', '0722000111',
                       '712345678', '25471234567890', '0712 345 678'])


def date():
    d, m, y = rng.randint(1, 28), rng.randint(1, 12), rng.choice([26, 27, 2026])
    return rng.choice([f'{d}/{m}/{y}', f'{d:02d}/{m:02d}/{y}', f'{m}/{d}/{y}', f'{d}-{m}-{y}', f'2026-{m:02d}-{d:02d}', f'{d}.{m}.{y}'])


def time_of_day(ampm=True):
    h, mi = rng.randint(1, 12), rng.randint(0, 59)
    if ampm:
        return f'{h}:{mi:02d} ' + rng.choice(['AM', 'PM', 'am', 'pm']) if rng.random() < 0.8 else f'{h}:{mi:02d}{rng.choice(["AM", "pm"])}'
    return f'{rng.randint(0, 23):02d}:{mi:02d}' + (f':{rng.randint(0, 59):02d}' if rng.random() < 0.5 else '')


def balance():
    return rng.choice([f'New M-PESA balance is {money("Ksh")}.', f'New business balance is {money("Ksh")}.',
                       f'New Account balance is {money("Ksh")}.', f'New Utility balance is {money("Ksh")}',
                       f'New Pochi balance is {money("Ksh")}. To access your funds, Dial *334#.', '',
                       f'Transaction cost, {money("Ksh")}.', f'balance is {money("Ksh")}. Thanks', f'Your balance: {money("KES")}'])


def personal():
    return (f'{code()} Confirmed.{rng.choice(["", " "])}You have received {money()} from {name()} {phone() if rng.random() < 0.7 else ""} '
            f'on {date()} at {time_of_day()} {balance()}')


def till():
    return f'{code()} Confirmed. on {date()} at {time_of_day()} {money()} received from {phone()} {name()}. {balance()}'


def paybill():
    return (f'{code()} Confirmed. on {date()} at {time_of_day()} {money()} received from {phone()} {name()}. Account Number '
            f'{rng.choice(["INV-1042", "1234", "A/B#7", "x" * 50, "-bad"])} {balance()}')


def jumbe():
    parts = [f'{code()} Confirmed.', f'Amount: {money()}.' if rng.random() < 0.9 else 'Amount: sixty.']
    if rng.random() < 0.9:
        parts.append(rng.choice([f'Paid to: {name()}', 'TILL: 123456', 'Paybill: 400200', 'Till No: 555', 'Business Number: 9']))
    if rng.random() < 0.3:
        parts.append(f'Account: {rng.choice(["INV-1042", "77"])}')
    if rng.random() < 0.9:
        parts.append(rng.choice([f'From: {name()}', f'From: {name()} {phone()}', 'From: ', f'Customer: {name()}', f'JumbeID: {name()}']))
    if rng.random() < 0.8:
        parts.append(rng.choice([f'Date: {date()} at {time_of_day(False)}.', f'Date: {date()} Time: {time_of_day(False)}',
                                 f'Date: 19 Nov 2026 at {time_of_day(False)}.', f'Date: 3rd March, 2026', f'Date: {date()}']))
    if rng.random() < 0.5:
        parts.append('MPESA Jumbe! A public-friendly SMS.')
    sep = rng.choice([' ', '\n', '\r\n', '. '])
    return sep.join(parts)


def coop():
    return (f'Dear {name()}, you have{rng.choice([" ", chr(10)])}received {money(rng.choice(["Ksh. ", "Ksh ", "KES "]))} from '
            f'{phone() + " " if rng.random() < 0.3 else ""}{name()}{" for " + rng.choice(["01192012345649", "0119****5649", "A/C 1234", "account no. 99"]) if rng.random() < 0.8 else ""} '
            f'on {date()}{" at " + time_of_day(False) if rng.random() < 0.8 else ""}. {rng.choice(["MPESA Ref.", "M-PESA Ref:", "Ref", "Reference No."])} {code()}'
            f'{rng.choice(["..", ".", "", ". Thank you for banking with us."])}')


def equity():
    return (f'Confirmed. {money(rng.choice(["KES. ", "KES ", "Ksh "]))} from {name()}{" " + phone() if rng.random() < 0.3 else ""} '
            f'received Ref. {code()} on {date()} at {time_of_day(False)}. Thank you')


def paid_out():
    return rng.choice([
        f'{code()} Confirmed. {money()} sent to {name()} {phone()} on {date()} at {time_of_day()}. {balance()}',
        f'{code()} Confirmed. {money()} paid to {name()}. on {date()} at {time_of_day()}.{balance()}',
        f'{code()} Confirmed. You sent: {money()}. Received by: {name()}. Your JumbeID: NK_74.',
        f'{code()} Confirmed. You have paid {money()} to {name()}. Received thanks.',
        f'{code()} Confirmed. Reversal of transaction received {money()}.',
        f'{code()} Confirmed. You bought {money()} of airtime on {date()} at {time_of_day()}.',
    ])


TEMPLATES = [personal, till, paybill, jumbe, coop, equity, paid_out]

WHITESPACE = [' ', '  ', '\n', '\r\n', '\t', '\u00a0', '\u2007', '\u202f', ' \u00a0 ', '\u2028', '\x0b', '\x0c']


def respace(text):
    words = text.split(' ')
    out = words[0]
    for w in words[1:]:
        out += (rng.choice(WHITESPACE) if rng.random() < 0.15 else ' ') + w
    return out


def mutate(text):
    if not text:
        return text
    op = rng.choice(['cut', 'drop', 'double', 'case', 'char', 'prefix', 'suffix', 'swap', 'dot'])
    words = text.split(' ')
    if op == 'cut':
        return text[:rng.randrange(len(text))]
    if op == 'drop' and len(words) > 2:
        del words[rng.randrange(len(words))]
        return ' '.join(words)
    if op == 'double' and words:
        i = rng.randrange(len(words))
        words.insert(i, words[i])
        return ' '.join(words)
    if op == 'case':
        return text.lower() if rng.random() < 0.5 else text.upper()
    if op == 'char':
        i = rng.randrange(len(text))
        return text[:i] + rng.choice('.,:;-/*# xX0aA\u00e9') + text[i + 1:]
    if op == 'prefix':
        return rng.choice(['Hello ', ' ', '\n', 'MPESA: ', 'Confirmed. ']) + text
    if op == 'suffix':
        return text + rng.choice([' ', '.', '..', ' Thank you.', ' balance is Ksh5.00', '\n', ' New M-PESA balance is Ksh1.00'])
    if op == 'swap' and len(words) > 3:
        i = rng.randrange(len(words) - 1)
        words[i], words[i + 1] = words[i + 1], words[i]
        return ' '.join(words)
    if op == 'dot':
        return text.replace('.', '', 1)
    return text


messages = list(BASE)
for _ in range(2600):
    messages.append(respace(rng.choice(TEMPLATES)()))
for _ in range(1400):
    source = rng.choice(messages[:len(BASE)] + [rng.choice(TEMPLATES)() for _ in range(3)])
    m = source
    for _ in range(rng.randint(1, 3)):
        m = mutate(m)
    messages.append(m)
# Lengths around the limits (1600 characters; 6400 bytes).
messages.append('SJK1ABC2DE Confirmed. You have received Ksh500.00 from JOHN. ' + 'y' * (1600 - 61))
messages.append('SJK1ABC2DE Confirmed. You have received Ksh500.00 from JOHN. ' + 'y' * (1600 - 60))
messages.append('SJK1ABC2DE Confirmed. You have received Ksh500.00 from JOHN. ' + '\u00e9' * 1530)
messages.append('SJK1ABC2DE Confirmed. You have received Ksh500.00 from JOHN. ' + '\u20ac' * 1530)

seen = set()
unique = []
for m in messages:
    if m not in seen:
        seen.add(m)
        unique.append(m)

json.dump({'messages': unique, 'senders': SENDERS}, sys.stdout, ensure_ascii=True)
