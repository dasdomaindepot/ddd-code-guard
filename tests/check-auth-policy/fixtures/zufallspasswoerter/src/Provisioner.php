<?php

$hasher->hashPassword($user, random_bytes(16));
$hasher->hashPassword(
    $this->serviceUser, // Benutzer, it's fine
    \bin2hex(\random_bytes(48)),
);
$hasher->hashPassword($user, base64_encode(random_bytes(/* Bytes */ 24)));
