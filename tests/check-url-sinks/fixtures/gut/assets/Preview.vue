<template>
  <a :href="'./docs/' + section">Dokumentation</a>
  <a v-bind:href="['https:'].includes(new URL(target).protocol) ? target : '/start'">Weiter</a>
  <a :href="['docs.example.invalid'].includes(new URL(target).hostname) ? target : '/start'">Weiter</a>
  <img :src="urls.safeUrl(image)" alt="Vorschau">
  <img src="/fallback.png" alt="Vorschau">
</template>
<script>
const example = '<img :src="ignored">';
</script>
