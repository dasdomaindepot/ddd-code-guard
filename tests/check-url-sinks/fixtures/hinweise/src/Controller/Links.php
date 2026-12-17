<?php

final class Links
{
    public function show(Request $request): Response
    {
        return $this->redirect(
            $request->query->get('synthetic-secret-marker')
        );
    }

    public function preview(Request $request): Response
    {
        $target = $request->query->get('next');
        return new \Symfony\Component\HttpFoundation\RedirectResponse($target);
    }

    public function route(): Response
    {
        return $this->redirectToRoute(route: $_GET['route']);
    }

    public function unrelated(string $target): Response
    {
        return new \RedirectResponse(in_array(parse_url($target, PHP_URL_HOST), ['docs.example.invalid'], true)
            ? '/start' : $target);
    }
}
