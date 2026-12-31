// Testa o limpar-repetidas.mjs no emulador. Rodar: npm test
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { acharRepetidas, apagar } from './limpar-repetidas.mjs';

process.env.FIRESTORE_EMULATOR_HOST ??= '127.0.0.1:8188';

test('sai só cópia idêntica, sem uso e nunca editada', async () => {
  initializeApp({ projectId: 'demo-arion' });
  const db = getFirestore();
  for (const c of ['grupos', 'acervo']) await db.recursiveDelete(db.collection(c));
  const s = (id, m = {}) => db.doc(`acervo/${id}`).set({
    id, title: 'A Paz', artist: 'Roupa Nova', key: 'q', dono: 'eu@x.com', versao: 1,
    sections: [{ n: '', l: [{ l: 'oi', c: [{ s: 'G', i: 0 }] }] }], updatedAt: '2026-12-31', ...m,
  });
  await s('a', { updatedAt: '2026-12-01' });
  await s('b'); await s('c');
  await s('emUso');
  await s('comVersao'); await s('v', { obra: 'comVersao', nomeVersao: 'Outra' });
  await s('editada', { versao: 2 });
  await s('outroTom', { key: 'G' });
  await s('alheia', { dono: 'z@x.com' });
  await db.doc('grupos/g').set({ nome: 'G' });
  await db.doc('grupos/g/musicas/m').set({ id: 'm', baseId: 'emUso' });

  const r = await acharRepetidas(db, 'eu@x.com');
  assert.equal(r.length, 1);
  assert.deepEqual(r[0].saem.map((d) => d.id).sort(), ['a', 'b', 'c']);
  await apagar(db, r, 'eu@x.com', () => {});
  const q = await db.collection('acervo').get();
  assert.deepEqual(q.docs.filter((d) => !d.data().apagada).map((d) => d.id).sort(),
    ['alheia', 'comVersao', 'editada', 'emUso', 'outroTom', 'v']);
  assert.equal(q.docs.find((d) => d.id === 'b').data().sections, undefined);
  assert.equal((await acharRepetidas(db, 'eu@x.com')).length, 0);
});
