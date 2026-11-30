-- Disposable ONLY. The other five Gate64 publisher signatures are real
-- in the shared B4 suite. Missing project/fleet publishers are fail-closed
-- compatibility doubles solely for Gate64's source-patch preflight.
do $$ begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then raise exception 'G64_G65_DISPOSABLE_ONLY'; end if;
end $$;
create function public.onexa_post_project_cost(_document_id uuid,_period_code text)
returns uuid language plpgsql as $$
declare _actor uuid:=auth.uid(); _document public.onexa_business_documents%rowtype;
begin
 select * into _document from public.onexa_business_documents where id=_document_id;
 if _actor = _document.created_by then raise exception 'ONEXA_POSTER_MUST_DIFFER_FROM_CREATOR'; end if;
 raise exception 'G64_G65_PROJECT_PUBLISHER_NOT_INSTALLED';
end $$;
create function public.onexa_post_fleet_trip_cost(_document_id uuid,_period_code text)
returns uuid language plpgsql as $$
declare _actor uuid:=auth.uid(); _document public.onexa_business_documents%rowtype;
begin
 select * into _document from public.onexa_business_documents where id=_document_id;
 if _actor = _document.created_by then raise exception 'ONEXA_POSTER_MUST_DIFFER_FROM_CREATOR'; end if;
 raise exception 'G64_G65_FLEET_PUBLISHER_NOT_INSTALLED';
end $$;
