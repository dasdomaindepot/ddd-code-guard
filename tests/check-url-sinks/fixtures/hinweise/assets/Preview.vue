<template>
  <a :href="target">Weiter</a>
  <img v-bind:src="image" alt="Vorschau">
  <img :src="['https:', 'unknown:'].includes(new URL(image).protocol) ? image : '/fallback.png'" alt="Vorschau">
  <img :src="['https:'].includes(new URL(other).protocol) ? image : '/fallback.png'" alt="Vorschau">
</template>
