<?php

$mail = <<<TEXT
Here's your account.
TEXT;

$hasher->hashPassword($user, $request->get('password'));
