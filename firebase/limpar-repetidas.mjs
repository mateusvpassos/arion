// Tira do acervo as cópias idênticas da mesma música (o erro das várias abas
// que republicavam a música sem parar). Uma de cada sempre fica.
//
// Rodar (credencial de admin: ver excluir-contas.mjs):
//   node limpar-repetidas.mjs dono@x.com             só mostra o que sairia
//   node limpar-repetidas.mjs dono@x.com --aplicar   guarda um backup e apaga
//
// Só sai cópia do dono, igual em tudo que o músico vê, nunca editada
// (versao <= 1), que nenhuma música de grupo usa (baseId) e sem outra versão
// ligada (obra). Vira lápide sem conteúdo: apagar o documento de vez não
// avisaria os aparelhos que já têm a cópia guardada.
import { writeFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';

// ordem das chaves não importa
const estavel = (v) => Array.isArray(v) ? v.map(estavel)
  : v && typeof v === 'object' ? Object.keys(v).sort().map((k) => [k, estavel(v[k])]) : v;
const conteudo = (j) => JSON.stringify([j.title ?? '', j.artist ?? '', j.key ?? 'C', j.capo ?? 0, j.bpm ?? 0,
  j.notes ?? '', j.tags ?? [], j.tempos ?? [], j.momentos ?? [], j.nomeVersao ?? '', j.editores ?? [],
  estavel(j.sections ?? [])]);

/** [{ fica, saem }] (documentos do acervo). */
export async function acharRepetidas(db, dono) {
  const usadas = new Set();
  for (const g of await db.collection('grupos').listDocuments()) {
    for (const d of (await g.collection('musicas').select('baseId', 'apagada').get()).docs) {
      if (!d.data().apagada && d.data().baseId) usadas.add(d.data().baseId);
    }
  }
  const vivas = (await db.collection('acervo').get()).docs.filter((d) => !d.data().apagada);
  const obras = new Set(vivas.map((d) => d.data().obra).filter(Boolean));
  const m = new Map();
  for (const d of vivas) {
    const j = d.data();
    if (j.dono !== dono || j.obra) continue;
    const k = conteudo(j);
    m.set(k, [...(m.get(k) ?? []), d]);
  }
  const presa = (d) => usadas.has(d.id) || obras.has(d.id);
  const quando = (d) => d.data().updatedAt ?? '';
  return [...m.values()].map((l) => {
    l.sort((a, b) => Number(presa(b)) - Number(presa(a)) || quando(a).localeCompare(quando(b)));
    return { fica: l[0], saem: l.slice(1).filter((d) => !presa(d) && (d.data().versao ?? 0) <= 1) };
  }).filter((r) => r.saem.length);
}

export async function apagar(db, repetidas, dono, log = console.log) {
  const l = repetidas.flatMap((r) => r.saem);
  for (let i = 0; i < l.length; i += 200) {
    const b = db.batch();
    // lastUpdateTime: se alguém editou a cópia depois da leitura, o lote falha
    for (const d of l.slice(i, i + 200)) {
      b.delete(d.ref, { lastUpdateTime: d.updateTime });
      b.set(d.ref, { id: d.id, dono, apagada: true, apagadaPor: dono, apagadaPorNome: 'limpeza de repetidas',
        updatedAt: new Date().toISOString() });
    }
    await b.commit();
    log(`apagadas ${Math.min(i + 200, l.length)} de ${l.length}`);
  }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const aplicar = process.argv.includes('--aplicar');
  const dono = process.argv.slice(2).find((a) => !a.startsWith('--'))?.toLowerCase();
  if (!dono) { console.error('Falta o e-mail do dono.'); process.exit(1); }
  initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? 'arion-cifras' });
  const db = getFirestore();
  const reps = await acharRepetidas(db, dono);
  for (const { fica, saem } of reps) {
    console.log(`${fica.data().title} | ${fica.data().artist ?? ''}: saem ${saem.length}, fica ${fica.id}`);
  }
  const total = reps.reduce((n, r) => n + r.saem.length, 0);
  console.log(`Total: ${total} cópias de ${reps.length} músicas.`);
  if (aplicar && total) {
    const arq = `repetidas-backup-${Date.now()}.json`;
    writeFileSync(arq, JSON.stringify(reps.flatMap((r) => r.saem.map((d) => ({ id: d.id, dados: d.data() }))), null, 1));
    console.log(`Backup: ${arq}`);
    await apagar(db, reps, dono);
  } else if (total) console.log('Nada foi apagado. Rode de novo com --aplicar.');
}
