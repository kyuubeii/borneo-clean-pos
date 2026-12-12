/**
 * Getting to a customer and getting hold of them: the address as one line, the
 * map links for it, and a phone number in the shape WhatsApp wants. Pure, so the
 * server, the web UI and the tests share it. The iPhone app mirrors these rules
 * in `ios/BorneoClean/UI/Components.swift` (AddressMenu / PhoneMenu).
 */

type AddressParts = { line1?: string | null; line2?: string | null; city?: string | null; postcode?: string | null };

/** The whole address on one line. A map search on line 1 and the city alone
 *  drops the taman or the postcode that tells two "Lot 12"s apart. */
export const addressLine = (a: AddressParts | null | undefined): string =>
  a ? [a.line1, a.line2, a.city, a.postcode].map((x) => x?.trim()).filter(Boolean).join(", ") : "";

/** Search links for an address. These are universal links: on a phone they open
 *  the app when it is installed and the website when it is not. */
export function mapLinks(address: string) {
  const q = encodeURIComponent(address);
  return {
    waze: `https://waze.com/ul?navigate=yes&q=${q}`,
    google: `https://www.google.com/maps/search/?api=1&query=${q}`,
    apple: `https://maps.apple.com/?q=${q}`,
  };
}

/**
 * The first web link in a piece of pasted text, or null. Sharing a place from
 * Waze or Google Maps into WhatsApp gives "Name of place\nhttps://…", and that
 * whole message is what gets pasted into the map-link box.
 */
export function extractLink(text: string): string | null {
  const m = text.match(/https?:\/\/[^\s<>"']+/i);
  if (!m) return null;
  const link = m[0].replace(/[.,;:!?)\]]+$/, "");
  try { return new URL(link).href.length > 0 ? link : null; } catch { return null; }
}

/**
 * A phone number as WhatsApp's wa.me wants it: digits only, country code first.
 * Numbers here are written the local way ("012-345 6789"), so a leading 0 is a
 * Malaysian number and gets 60. Null when there is nothing dialable.
 */
export function whatsappNumber(phone: string | null | undefined): string | null {
  const raw = (phone ?? "").trim();
  let digits = raw.replace(/\D/g, "");
  if (raw.startsWith("+")) { /* already international */ }
  else if (digits.startsWith("00")) digits = digits.slice(2);
  else if (digits.startsWith("0")) digits = "60" + digits.slice(1);
  return digits.length >= 8 ? digits : null;
}

export const whatsappLink = (phone: string | null | undefined): string | null => {
  const n = whatsappNumber(phone);
  return n ? `https://wa.me/${n}` : null;
};

/** What `tel:` should dial: the digits and a leading plus, nothing else. */
export const telLink = (phone: string): string => `tel:${phone.replace(/[^+\d]/g, "")}`;
