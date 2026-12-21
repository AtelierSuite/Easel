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
