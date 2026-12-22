import { deflateSync } from "node:zlib";

export function pdfObjects(objects) {
  let pdf = "%PDF-1.5\n";
  const offsets = objects.map((object, i) => {
    const offset = pdf.length;
    pdf += `${i + 1} 0 obj\n${object}\nendobj\n`;
    return String(offset).padStart(10, "0") + " 00000 n \n";
  });
  const xref = pdf.length;
  pdf += "xref\n0 " + (objects.length + 1) + "\n0000000000 65535 f \n" + offsets.join("") + "trailer\n<< /Root 1 0 R /Size " + (objects.length + 1) + " >>\nstartxref\n" + xref + "\n%%EOF";
  return pdf;
}

export function typePDF(commands, encoding = "WinAnsiEncoding") {
  return Buffer.from(pdfObjects([
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 160] /Resources << /Font << /T 5 0 R >> >> /Contents 4 0 R >>",
    "<< /Length " + commands.length + " >>\nstream\n" + commands + "\nendstream",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-BoldOblique /Encoding /" + encoding + " >>",
  ]));
}

export function mappedPDF(data, mapping, collection = "Identity", simple = false) {
  const commands = "BT /T 18 Tf 20 110 Td " + data + " ET";
  const stream = value => "<< /Length " + value.length + " >>\nstream\n" + value + "\nendstream";
  const face = simple ? "/TrueType /Encoding << /Differences [65 /a] >>" : "/Type0 /Encoding /Identity-H /DescendantFonts [6 0 R]";
  return Buffer.from(pdfObjects([
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 160] /Resources << /Font << /T 5 0 R >> >> /Contents 4 0 R >>",
    stream(commands),
    "<< /Type /Font /Subtype " + face + " /BaseFont /ABCDEF+Helvetica " + (mapping ? "/ToUnicode 7 0 R" : "") + " >>",
    "<< /Type /Font /Subtype /CIDFontType2 /CIDSystemInfo << /Registry (Adobe) /Ordering (" + collection + ") /Supplement 0 >> >>",
    stream("begincmap\n" + mapping + "\nendcmap"),
  ]));
}

export function compressedPDF({ predictor = true, slot = 2, width = 4, first = 0 } = {}) {
  const contents = "BT /T 18 Tf 20 110 Td (Compressed) Tj ET";
  const source = typePDF(contents).toString();
  let body = "", header = "", pdf = "%PDF-1.7\n";
  for (const id of [1, 2, 3, 5]) {
    header += id + " " + body.length + " ";
    body += source.split(id + " 0 obj\n")[1].split("endobj")[0];
  }
  function stream(id, fields, bytes) {
    const start = pdf.length;
    const data = deflateSync(bytes);
    pdf += id + " 0 obj\n<< " + fields + " /Filter /FlateDecode /Length " + data.length + " >>\nstream\n";
    pdf += data.toString("latin1") + "\nendstream\nendobj\n";
    return start;
  }
  const content = stream(4, "", contents);
  const objects = stream(6, "/Type /ObjStm /N 4 /First " + (first || header.length), header + body);
  const offset = pdf.length;
  const entries = [[0, 0, 65535], [2, 6, 0], [2, 6, 1], [2, 6, slot], [1, content, 0], [2, 6, 3], [1, objects, 0], [1, offset, 0]];
  let previous = Buffer.alloc(7);
  const rows = entries.map(([kind, value, index]) => {
    const row = Buffer.alloc(7, kind);
    row.writeUInt32BE(value, 1);
    row.writeUInt16BE(index, 5);
    if (!predictor) return row;
    const diff = Buffer.from([2, ...row.map((v, i) => v - previous[i])]);
    previous = row;
    return diff;
  });
  const params = predictor ? " /DecodeParms << /Predictor 12 /Columns 7 >>" : "";
  stream(7, "/Type /XRef /Root 1 0 R /Size 8 /Index [0 4 4 4] /W [1 " + width + " 2]" + params, Buffer.concat(rows));
  return Buffer.from(pdf + "startxref\n" + offset + "\n%%EOF", "latin1");
}
