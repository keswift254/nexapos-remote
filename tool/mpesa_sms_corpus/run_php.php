<?php

declare(strict_types=1);

// Reads every message of the corpus (generate.py) with the shop server's own reader and writes what it made of each: the
// expected answers test/domain/mpesa_sms_test.dart checks the app's copy of the reader against.
//
//   php tool/mpesa_sms_corpus/run_php.php <publish-platform>/app/Services/MpesaSms.php corpus_in.json > test/fixtures/mpesa_sms_corpus.json

if ($argc !== 3) {
    fwrite(STDERR, "usage: php run_php.php <path to MpesaSms.php> <corpus_in.json>\n");
    exit(2);
}
require $argv[1];

use Platform\Services\MpesaSms;

$in = json_decode((string) file_get_contents($argv[2]), true, 512, JSON_THROW_ON_ERROR);
$messages = [];
foreach ($in['messages'] as $text) {
    $messages[] = ['text' => $text, 'payment' => MpesaSms::parse($text)];
}
$senders = [];
foreach ($in['senders'] as $sender) {
    $senders[] = ['sender' => $sender, 'person' => MpesaSms::fromPerson($sender)];
}
echo json_encode(
    [
        'about' => 'Messages and what the shop server\'s reader (MpesaSms.php, sha256 ' . hash_file('sha256', $argv[1])
            . ') made of each. Made by tool/mpesa_sms_corpus; checked by test/domain/mpesa_sms_test.dart.',
        'messages' => $messages,
        'senders' => $senders,
    ],
    JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT
), "\n";
