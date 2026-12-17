<?php

final class Links
{
    public function show(Request $request): Response
    {
        // return $this->redirect($ignored);
        $example = 'new RedirectResponse($ignored)';
        return $this->redirectToRoute('app_home', ['id' => $request->query->get('id')]);
    }

    public function relative(string $target): Response
    {
        return $this->redirect('/docs/' . $target);
    }

    public function validated(string $target): Response
    {
        return new RedirectResponse($this->requireAllowedUrl($target));
    }

    public function allowlisted(string $target): Response
    {
        return $this->redirect(
            in_array(parse_url($target, PHP_URL_HOST), ['docs.example.invalid'], true)
                ? $target : '/start'
        );
    }

    public function generated(): Response
    {
        return $this->redirect($this->generateUrl('app_home'));
    }
}
