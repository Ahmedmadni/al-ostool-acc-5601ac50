import { createFileRoute } from "@tanstack/react-router";
import { useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { PageHeader } from "@/components/layout/page-header";
import { Card } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { fmtSAR } from "@/lib/format";
import { readExcel, exportToExcel } from "@/lib/export";
import { Upload, FileSpreadsheet, Printer } from "lucide-react";
import { toast } from "sonner";
import { fetchTrialBalance } from "@/lib/financials";
import { prepareTrialBalanceImport } from "@/lib/accounting/trial-balance-import";

export const Route = createFileRoute("/_authenticated/trial-balance/")({ component: Page });

function Page() {
  const qc = useQueryClient();
  const [period, setPeriod] = useState(new Date().toISOString().slice(0, 7));
  const [importing, setImporting] = useState(false);
  const entriesQuery = useQuery({
    queryKey: ["tb", period],
    queryFn: () => fetchTrialBalance(period),
    enabled: !!period,
  });
  const entries = entriesQuery.data ?? [];
  const upload = async (f: File | null) => {
    if (!f || importing || !period) return;
    setImporting(true);
    const targetPeriod = period;
    try {
      const payload = prepareTrialBalanceImport(await readExcel(f));
      const { data, error } = await supabase.rpc("onexa_replace_imported_trial_balance", {
        _period: targetPeriod, _rows: payload,
      });
      if (error) {
        if (error.code === "PGRST202" || error.code === "42883")
          throw new Error("الاستيراد الآمن غير مفعّل في قاعدة البيانات بعد. لم يتم حذف الميزان السابق.");
        throw error;
      }
      if (data !== payload.length) throw new Error("تعذر تأكيد اكتمال الاستيراد؛ حدّث البيانات للتحقق.");
      toast.success(`تم استيراد ${data} حساب لفترة ${targetPeriod}`);
      await qc.invalidateQueries();
    } catch (e) {
      toast.error(e instanceof Error ? e.message : (e as {message?: string})?.message ?? "تعذر الاستيراد");
    } finally { setImporting(false); }
  };

  const totalDebit = entries.reduce((s, e) => s + Number(e.debit ?? 0), 0);
  const totalCredit = entries.reduce((s, e) => s + Number(e.credit ?? 0), 0);

  const exportRows = (entries as any[]).map((e) => ({
    الكود: e.account_code, الاسم: e.account_name, النوع: e.account_type ?? "—",
    مدين: e.debit, دائن: e.credit, الرصيد: e.balance,
  }));

  return (
    <div>
      <PageHeader
        title="تحليل ميزان المراجعة"
        description="استيراد ميزان المراجعة من النظام المحاسبي وتحليله"
        actions={
          <div className="flex flex-wrap gap-2 no-print">
            <Button variant="outline" disabled={entriesQuery.isError || entriesQuery.isLoading || !entries.length || importing} onClick={() => exportToExcel(exportRows, `trial_balance_${period}`)} className="gap-1"><FileSpreadsheet className="w-4 h-4" /> Excel</Button>
            <Button variant="outline" disabled={entriesQuery.isError || entriesQuery.isLoading || !entries.length || importing} onClick={() => window.print()} className="gap-1"><Printer className="w-4 h-4" /> طباعة</Button>
          </div>
        }
      />
      <Card className="p-4 mb-4 flex items-center gap-3 flex-wrap">
        <div>
          <label className="text-sm font-medium">الفترة:</label>
          <Input type="month" disabled={importing} value={period} onChange={(e) => setPeriod(e.target.value)} className="w-40 mt-1" />
        </div>
        <label className="flex items-center gap-2 cursor-pointer">
          <Upload className="w-4 h-4" />
          <Input type="file" disabled={importing || !period} accept=".xlsx,.csv" onChange={(e) => { const file=e.target.files?.[0] ?? null; e.target.value=""; void upload(file); }} className="max-w-xs" />
        </label>
      </Card>
      {importing && <Card className="p-4 mb-4" role="status">جارٍ التحقق من الملف واستبدال الميزان…</Card>}
      {entriesQuery.isError ? <Card role="alert" className="p-4 text-destructive">تعذر تحميل ميزان المراجعة.</Card> :
       entriesQuery.isLoading ? <Card role="status" className="p-4">جارٍ تحميل الميزان…</Card> : <>
      <div className="grid grid-cols-3 gap-4 mb-4">
        <Card className="p-4"><div className="text-sm text-muted-foreground">إجمالي المدين</div><div className="text-2xl font-bold mt-1">{fmtSAR(totalDebit)}</div></Card>
        <Card className="p-4"><div className="text-sm text-muted-foreground">إجمالي الدائن</div><div className="text-2xl font-bold mt-1">{fmtSAR(totalCredit)}</div></Card>
        <Card className="p-4"><div className="text-sm text-muted-foreground">الفرق</div><div className={`text-2xl font-bold mt-1 ${Math.abs(totalDebit - totalCredit) < 0.01 ? "text-success" : "text-destructive"}`}>{fmtSAR(totalDebit - totalCredit)}</div></Card>
      </div>
      <Card>
        <Table>
          <TableHeader><TableRow><TableHead>الكود</TableHead><TableHead>الاسم</TableHead><TableHead>النوع</TableHead><TableHead>مدين</TableHead><TableHead>دائن</TableHead><TableHead>الرصيد</TableHead></TableRow></TableHeader>
          <TableBody>
            {entries.length === 0 && <TableRow><TableCell colSpan={6} className="text-center py-8 text-muted-foreground">لم يتم استيراد بيانات لهذه الفترة بعد.</TableCell></TableRow>}
            {entries.map((e: any) => (
              <TableRow key={e.id}>
                <TableCell className="font-mono text-xs">{e.account_code}</TableCell>
                <TableCell>{e.account_name}</TableCell>
                <TableCell>{e.account_type ?? "—"}</TableCell>
                <TableCell>{fmtSAR(e.debit)}</TableCell>
                <TableCell>{fmtSAR(e.credit)}</TableCell>
                <TableCell className="font-semibold">{fmtSAR(e.balance)}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </Card>
      </>}
    </div>
  );
}
