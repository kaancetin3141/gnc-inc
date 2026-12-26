// İletişim formundan gelen okunmamış mesajları listeler.
//   bun scripts/mesajlar.ts            → listele
//   bun scripts/mesajlar.ts --okundu   → listele ve okundu işaretle
import { db } from "../src/lib/db";

const messages = await db.contactMessage.findMany({ where: { read: false }, orderBy: { createdAt: "asc" } });
for (const m of messages) {
  console.log(`\n${m.createdAt.toLocaleString("tr-TR", { timeZone: "Europe/Istanbul" })}  ${m.name} <${m.email}>`);
  if (m.subject) console.log(`Konu: ${m.subject}`);
  console.log(m.message);
}
console.log(`\n${messages.length} okunmamış mesaj`);
if (process.argv.includes("--okundu")) {
  await db.contactMessage.updateMany({ where: { id: { in: messages.map((m) => m.id) } }, data: { read: true } });
}
await db.$disconnect();
