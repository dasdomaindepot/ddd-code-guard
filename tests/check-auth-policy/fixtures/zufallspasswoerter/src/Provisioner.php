<?php

$hasher->hashPassword($user, random_bytes(16));
$hasher->hashPassword(
    $repository->findOneBy(['name' => 'example', 'active' => true]),
    \bin2hex(\random_bytes(48)),
);
$hasher->hashPassword($user, base64_encode(random_bytes(/* Bytes */ 24)));
