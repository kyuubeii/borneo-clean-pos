"use client";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { useT } from "./I18nProvider";
import { toast } from "./ui";
import { mapLinks, telLink, whatsappLink } from "@/lib/contact";

/**
 * An address or a phone number you can act on. Clicking it opens a short menu:
 * for an address Waze, Google Maps, Apple Maps and copy; for a number call,
 * WhatsApp and copy. The iPhone app has the same menus (AddressMenu, PhoneMenu).
 */

type Item = { label: string; href?: string; onPick?: () => void };

function LinkMenu({ label, items, align = "left", className = "" }: { label: ReactNode; items: Item[]; align?: "left" | "right"; className?: string }) {
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLSpanElement>(null);

  useEffect(() => {
    if (!open) return;
    const outside = (e: MouseEvent | TouchEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false); };
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") setOpen(false); };
    document.addEventListener("mousedown", outside);
    document.addEventListener("touchstart", outside);
    document.addEventListener("keydown", esc);
    return () => {
      document.removeEventListener("mousedown", outside);
      document.removeEventListener("touchstart", outside);
      document.removeEventListener("keydown", esc);
    };
  }, [open]);

  const row = "block w-full px-3 py-2 text-left text-sm font-normal text-ink-700 hover:bg-ink-50";
  return (
    <span ref={ref} className="relative inline-block max-w-full print:static">
      <button type="button" aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen((o) => !o)}
        className={`max-w-full text-brand-600 hover:underline ${align === "right" ? "text-right" : "text-left"} ${className}`}>
        {label}
      </button>
      {open && (
        <span role="menu" className={`absolute z-30 mt-1 block w-48 rounded-lg border border-ink-200 bg-white py-1 shadow-lg print:hidden ${align === "right" ? "right-0" : "left-0"}`}>
          {items.map((it) => it.href
            ? <a key={it.label} role="menuitem" href={it.href} className={row} onClick={() => setOpen(false)}
                {...(it.href.startsWith("http") ? { target: "_blank", rel: "noopener noreferrer" } : {})}>{it.label}</a>
            : <button key={it.label} type="button" role="menuitem" className={row} onClick={() => { setOpen(false); it.onPick?.(); }}>{it.label}</button>)}
        </span>
      )}
    </span>
  );
}

async function copy(text: string, done: string) {
  try {
    await navigator.clipboard.writeText(text);
    toast(done);
  } catch {
    // Clipboard access is refused on plain http and in some in-app browsers.
    toast(text, "err");
  }
}

/** `mapUrl` is the pin saved on the address; when there is one it goes first,
 *  because it is the exact spot rather than a search. */
export function AddressLink({ address, mapUrl, children, align, className }: {
  address: string; mapUrl?: string | null; children?: ReactNode; align?: "left" | "right"; className?: string }) {
  const t = useT();
  const l = mapLinks(address);
  const pin = mapUrl && /^https?:\/\//i.test(mapUrl) ? mapUrl : null;
  return (
    <LinkMenu label={children ?? address} align={align} className={className} items={[
      ...(pin ? [{ label: t("addr.pin"), href: pin }] : []),
      { label: "Waze", href: l.waze },
      { label: t("addr.googleMaps"), href: l.google },
      { label: t("addr.appleMaps"), href: l.apple },
      { label: t("addr.copy"), onPick: () => copy(address, t("addr.copied")) },
    ]} />
  );
}

export function PhoneLink({ phone, align, className }: { phone: string; align?: "left" | "right"; className?: string }) {
  const t = useT();
  const wa = whatsappLink(phone);
  return (
    <LinkMenu label={phone} align={align} className={className} items={[
      { label: t("phone.call"), href: telLink(phone) },
      ...(wa ? [{ label: "WhatsApp", href: wa }] : []),
      { label: t("phone.copy"), onPick: () => copy(phone, t("phone.copied")) },
    ]} />
  );
}
