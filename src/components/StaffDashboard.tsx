"use client";
import Link from "next/link";
import { useT } from "./I18nProvider";
import { useAction, Badge, Money, Empty, Stat } from "./ui";
import { AddressLink } from "./ContactLinks";
import PageHeader from "./PageHeader";
import { fmtTime, fmtDate, minsToLabel } from "@/lib/dates";
import { useCurrentUser } from "./UserProvider";

/** What a cleaner sees: their own day, not the business's books. */
export default function StaffDashboard() {
  const t = useT();
  const me = useCurrentUser();
  const { data, loading } = useAction<any>("reports.myDay", {});

  if (loading) return <p className="text-sm text-ink-400">{t("common.loading")}</p>;

  return (
    <div className="space-y-4">
      <PageHeader title={`${t("common.today")} · ${data?.staffName ?? me.name}`} subtitle={fmtDate(new Date())} />

      <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat label={t("dash.todayJobs")} value={data?.jobsToday ?? 0} sub={`${data?.completedToday ?? 0} ${t("dash.completed").toLowerCase()}`} />
        <Stat label={t("staff.hoursWeek")} value={data?.hoursThisWeek ?? 0} />
        <Stat label={t("staff.earnedWeek")} value={<Money cents={data?.earnedThisWeekCents ?? 0} />} tone="good" />
        <Stat label={t("staff.upcomingJobs")} value={data?.upcomingJobs ?? 0} />
      </div>

      <div className="card">
        <div className="border-b border-ink-100 px-4 py-3"><p className="section-title">{t("dash.todayJobs")}</p></div>
        {!data?.jobs?.length ? <Empty text={t("dash.noJobsToday")} /> : (
          <div className="divide-y divide-ink-50">
            {data.jobs.map((j: any) => {
              return (
                <div key={j.id} className="p-4">
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0">
                      <p className="text-sm font-semibold text-ink-900">{j.customer}</p>
                      <p className="text-[11px] text-ink-400">
                        {fmtTime(new Date(j.time))} · {minsToLabel(j.durationMin)} · {j.ref}
                      </p>
                    </div>
                    <Badge status={j.status} label={t(`job.status.${j.status}`)} />
                  </div>
                  {j.address && <p className="mt-1.5 text-xs">📍 <AddressLink address={j.address} mapUrl={j.mapUrl} /></p>}
                  {j.checklistTotal > 0 && (
                    <p className="mt-1 text-[11px] text-ink-400">{t("job.checklist")}: {j.checklistDone}/{j.checklistTotal}</p>
                  )}
                  <div className="mt-2.5 flex gap-2">
                    <Link href={`/jobs/${j.id}`} className="btn-outline btn-sm flex-1">{t("common.view")}</Link>
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </div>
    </div>
  );
}
