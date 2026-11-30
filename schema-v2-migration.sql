-- ExamGuard 2.0 ADDITIVE migration. Run this in the EXISTING Supabase project.
-- It preserves existing teacher workspaces, tests and submissions. Do not drop tables.
alter table public.eg_tests add column if not exists settings jsonb not null default '{}'::jsonb;
alter table public.eg_questions add column if not exists question_type text not null default 'objective';
alter table public.eg_questions add column if not exists marks integer not null default 1;
alter table public.eg_questions alter column options drop not null;
alter table public.eg_questions alter column correct_index drop not null;
alter table public.eg_submissions add column if not exists answers jsonb not null default '{}'::jsonb;
alter table public.eg_submissions add column if not exists theory_pending boolean not null default false;
alter table public.eg_submissions add column if not exists theory_score numeric;
alter table public.eg_submissions add column if not exists theory_feedback text;
alter table public.eg_submissions add column if not exists reviewed_at timestamptz;
alter table public.eg_submissions add column if not exists released boolean not null default false;
-- Remove the old strict MCQ checks so theory questions can have no options/correct index.
alter table public.eg_questions drop constraint if exists eg_questions_options_check;
alter table public.eg_questions drop constraint if exists eg_questions_correct_index_check;
alter table public.eg_questions add constraint eg_questions_type_check check(question_type in ('objective','theory'));
alter table public.eg_questions add constraint eg_questions_marks_check check(marks between 1 and 100);
alter table public.eg_questions add constraint eg_questions_mcq_shape check(
 (question_type='objective' and jsonb_typeof(options)='array' and jsonb_array_length(options)=4 and correct_index between 0 and 3)
 or (question_type='theory' and (options is null or jsonb_typeof(options)='array') and correct_index is null)
);
create table if not exists public.eg_attempts(
 id uuid primary key default gen_random_uuid(), test_id uuid not null references public.eg_tests(id) on delete cascade,
 reg_number text not null, student_name text not null, state text not null default 'active',
 option_map jsonb not null default '{}'::jsonb, started_at timestamptz not null default now(), submitted_at timestamptz,
 unique(test_id,reg_number), check(state in ('active','submitted'))
);
alter table public.eg_attempts enable row level security;

create or replace function public.eg_create_test_v2(p_teacher_code text,p_password text,p_title text,p_code text,p_duration int,p_allow_calculator boolean,p_questions jsonb,p_settings jsonb)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare t public.eg_teachers; tid uuid; q jsonb; pos int:=0; testcode text; qt text; opts jsonb; ci int;
begin
 select * into t from public.eg_teachers where teacher_code=upper(regexp_replace(trim(coalesce(p_teacher_code,'')),'\s','','g'));
 if not found or t.password_hash<>crypt(coalesce(p_password,''),t.password_hash) then raise exception 'Teacher credentials are incorrect'; end if;
 if length(trim(coalesce(p_title,'')))<2 then raise exception 'Enter an assessment title'; end if;
 testcode:=upper(regexp_replace(trim(coalesce(p_code,'')),'\s','','g'));
 if length(testcode)<3 or length(testcode)>20 then raise exception 'Test code must be 3–20 characters'; end if;
 if p_duration<1 or p_duration>240 then raise exception 'Duration must be between 1 and 240 minutes'; end if;
 if jsonb_typeof(p_questions)<>'array' or jsonb_array_length(p_questions)<1 or jsonb_array_length(p_questions)>150 then raise exception 'Add between 1 and 150 questions'; end if;
 if coalesce((p_settings->>'max_students')::int,300) not between 1 and 1000 then raise exception 'Student capacity must be between 1 and 1000'; end if;
 insert into public.eg_tests(teacher_id,title,code,duration_minutes,allow_calculator,settings)
 values(t.id,trim(p_title),testcode,p_duration,coalesce(p_allow_calculator,false),coalesce(p_settings,'{}'::jsonb)) returning id into tid;
 for q in select value from jsonb_array_elements(p_questions) loop
  pos:=pos+1; qt:=coalesce(q->>'type','objective'); opts:=q->'options'; ci:=nullif(q->>'correct','')::int;
  if length(trim(coalesce(q->>'text','')))<1 then raise exception 'Question % is missing its text',pos; end if;
  if qt='objective' then
   if jsonb_typeof(opts)<>'array' or jsonb_array_length(opts)<>4 or ci not between 0 and 3 then raise exception 'Objective question % needs four options and a correct answer',pos; end if;
  elsif qt='theory' then opts:=null;ci:=null;
  else raise exception 'Unknown question type at question %',pos; end if;
  insert into public.eg_questions(test_id,position,question_text,options,correct_index,question_type,marks)
  values(tid,pos,trim(q->>'text'),opts,ci,qt,greatest(1,least(100,coalesce((q->>'marks')::int,1))));
 end loop;
 return jsonb_build_object('id',tid,'code',testcode);
exception when unique_violation then raise exception 'That test code is already in use. Remove the old test or choose another code.';
end $$;

create or replace function public.eg_get_test_v2(p_code text,p_student_name text,p_reg_number text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare t public.eg_tests; att public.eg_attempts; q record; qs jsonb:='[]'::jsonb; opts jsonb; mp jsonb:='{}'::jsonb; order_sql text; idx int; arr int[]; shuffled int[]; oneq jsonb; cap int; active_count int; maxa int;
begin
 select * into t from public.eg_tests where code=upper(regexp_replace(trim(coalesce(p_code,'')),'\s','','g'));
 if not found then return null; end if;
 if length(trim(coalesce(p_student_name,'')))<2 or length(trim(coalesce(p_reg_number,'')))<3 then raise exception 'Enter your name and admission/matriculation number'; end if;
 if exists(select 1 from public.eg_submissions s where s.test_id=t.id and s.reg_number=upper(trim(p_reg_number))) then raise exception 'This registration number has already submitted this assessment'; end if;
 update public.eg_attempts set state='submitted' where test_id=t.id and state='active' and started_at < now()-interval '4 hours';
 select * into att from public.eg_attempts where test_id=t.id and reg_number=upper(trim(p_reg_number));
 if found and att.state='submitted' and not exists(select 1 from public.eg_submissions s where s.test_id=t.id and s.reg_number=upper(trim(p_reg_number))) then
  update public.eg_attempts set state='active',started_at=now(),student_name=trim(p_student_name),option_map='{}'::jsonb where id=att.id returning * into att;
 end if;
 if not found then
  cap:=coalesce((t.settings->>'max_students')::int,300); maxa:=coalesce((t.settings->>'max_attempts')::int,1);
  select count(*) into active_count from public.eg_attempts where test_id=t.id and state='active';
  if active_count>=cap then raise exception 'This assessment has reached its student capacity. Ask your teacher for help.'; end if;
  insert into public.eg_attempts(test_id,reg_number,student_name) values(t.id,upper(trim(p_reg_number)),trim(p_student_name)) returning * into att;
 end if;
 for q in select * from public.eg_questions where test_id=t.id order by case when coalesce((t.settings->>'shuffle_questions')::boolean,false) then random() else position::double precision end loop
  opts:=q.options;
  if q.question_type='objective' and coalesce((t.settings->>'shuffle_options')::boolean,false) then
   arr:=array[0,1,2,3]; select array_agg(v order by random()) into shuffled from unnest(arr) v;
   opts:='[]'::jsonb; foreach idx in array shuffled loop opts:=opts||jsonb_build_array(q.options->idx); end loop;
   mp:=mp||jsonb_build_object(q.id::text,to_jsonb(shuffled));
  else mp:=mp||jsonb_build_object(q.id::text,'[0,1,2,3]'::jsonb); end if;
  oneq:=jsonb_build_object('id',q.id,'position',q.position,'question_text',q.question_text,'question_type',q.question_type,'marks',q.marks,'options',opts);
  qs:=qs||jsonb_build_array(oneq);
 end loop;
 update public.eg_attempts set option_map=mp where id=att.id;
 return jsonb_build_object('test',jsonb_build_object('id',t.id,'title',t.title,'code',t.code,'duration_minutes',t.duration_minutes,'allow_calculator',t.allow_calculator,'settings',t.settings),'questions',qs);
end $$;

create or replace function public.eg_submit_v2(p_test_code text,p_student_name text,p_reg_number text,p_answers jsonb,p_status text default 'submitted')
returns jsonb language plpgsql security definer set search_path=public as $$
declare t public.eg_tests; att public.eg_attempts; q record; v jsonb; got int; original int; points numeric:=0; total numeric:=0; theory_total numeric:=0; has_theory boolean:=false; maparr jsonb; statusval text;
begin
 select * into t from public.eg_tests where code=upper(regexp_replace(trim(coalesce(p_test_code,'')),'\s','','g'));
 if not found then raise exception 'Assessment not found'; end if;
 select * into att from public.eg_attempts where test_id=t.id and reg_number=upper(trim(p_reg_number)) and state='active' for update;
 if not found then raise exception 'Your active attempt was not found. Ask your teacher for help.'; end if;
 for q in select * from public.eg_questions where test_id=t.id loop
  if q.question_type='objective' then
   total:=total+q.marks; v:=p_answers->q.id::text;
   begin got:=(v->>'choice')::int; exception when others then got:=-1; end;
   maparr:=att.option_map->q.id::text;
   if got between 0 and 3 then
    begin original:=(maparr->>got)::int; exception when others then original:=got; end;
    if original=q.correct_index then points:=points+q.marks; end if;
   end if;
  else
   has_theory:=true;theory_total:=theory_total+q.marks;
   v:=p_answers->q.id::text;
   if length(coalesce(v->>'text',''))>20000 then raise exception 'A theory response is too long'; end if;
   if v->'file' is not null and length(coalesce(v->'file'->>'data',''))>4200000 then raise exception 'Attachment exceeds the 3 MB limit'; end if;
  end if;
 end loop;
 if has_theory then total:=total+theory_total; end if;
 statusval:=case when p_status in ('submitted','time_expired','pause_timeout') then p_status else 'submitted' end;
 insert into public.eg_submissions(test_id,student_name,reg_number,score,total,status,answers,theory_pending)
 values(t.id,trim(p_student_name),upper(trim(p_reg_number)),points,total,statusval,coalesce(p_answers,'{}'::jsonb),has_theory);
 update public.eg_attempts set state='submitted',submitted_at=now() where id=att.id;
 return jsonb_build_object('score',points,'total',total,'objective_total',(select coalesce(sum(marks),0) from public.eg_questions where test_id=t.id and question_type='objective'),'theory_pending',has_theory);
exception when unique_violation then raise exception 'This registration number has already submitted this assessment';
end $$;

create or replace function public.eg_delete_test(p_teacher_code text,p_password text,p_test_id uuid)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare t public.eg_teachers;
begin
 select * into t from public.eg_teachers where teacher_code=upper(regexp_replace(trim(coalesce(p_teacher_code,'')),'\s','','g'));
 if not found or t.password_hash<>crypt(coalesce(p_password,''),t.password_hash) then raise exception 'Teacher credentials are incorrect'; end if;
 delete from public.eg_tests where id=p_test_id and teacher_id=t.id;
 return found;
end $$;

create or replace function public.eg_teacher_results_v2(p_teacher_code text,p_password text,p_test_id uuid)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare t public.eg_teachers; outjson jsonb;
begin
 select * into t from public.eg_teachers where teacher_code=upper(regexp_replace(trim(coalesce(p_teacher_code,'')),'\s','','g'));
 if not found or t.password_hash<>crypt(coalesce(p_password,''),t.password_hash) then raise exception 'Teacher credentials are incorrect'; end if;
 if not exists(select 1 from public.eg_tests where id=p_test_id and teacher_id=t.id) then raise exception 'This assessment does not belong to your workspace'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'student_name',s.student_name,'reg_number',s.reg_number,'score',s.score,'total',s.total,'status',s.status,'submitted_at',s.submitted_at,'theory_pending',s.theory_pending,'theory_score',s.theory_score,'theory_feedback',s.theory_feedback) order by s.submitted_at desc),'[]'::jsonb)
 into outjson from public.eg_submissions s where s.test_id=p_test_id;
 return outjson;
end $$;

-- Grant only the RPC entry points used by the browser. No direct table access is opened.
revoke all on function public.eg_create_test_v2(text,text,text,text,int,boolean,jsonb,jsonb) from public;
revoke all on function public.eg_get_test_v2(text,text,text) from public;
revoke all on function public.eg_submit_v2(text,text,text,jsonb,text) from public;
revoke all on function public.eg_delete_test(text,text,uuid) from public;
revoke all on function public.eg_teacher_results_v2(text,text,uuid) from public;
grant execute on function public.eg_create_test_v2(text,text,text,text,int,boolean,jsonb,jsonb) to anon,authenticated;
grant execute on function public.eg_get_test_v2(text,text,text) to anon,authenticated;
grant execute on function public.eg_submit_v2(text,text,text,jsonb,text) to anon,authenticated;
grant execute on function public.eg_delete_test(text,text,uuid) to anon,authenticated;
grant execute on function public.eg_teacher_results_v2(text,text,uuid) to anon,authenticated;

create or replace function public.eg_teacher_submission_detail(p_teacher_code text,p_password text,p_submission_id uuid)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare t public.eg_teachers; s public.eg_submissions; qs jsonb;
begin
 select * into t from public.eg_teachers where teacher_code=upper(regexp_replace(trim(coalesce(p_teacher_code,'')),'\s','','g'));
 if not found or t.password_hash<>crypt(coalesce(p_password,''),t.password_hash) then raise exception 'Teacher credentials are incorrect'; end if;
 select * into s from public.eg_submissions where id=p_submission_id;
 if not found or not exists(select 1 from public.eg_tests x where x.id=s.test_id and x.teacher_id=t.id) then raise exception 'Submission not found in your workspace'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',q.id,'question_text',q.question_text,'question_type',q.question_type,'marks',q.marks,'student_text',s.answers->q.id::text->>'text','file_name',s.answers->q.id::text->'file'->>'name','file_type',s.answers->q.id::text->'file'->>'type','file_data',s.answers->q.id::text->'file'->>'data') order by q.position),'[]'::jsonb)
 into qs from public.eg_questions q where q.test_id=s.test_id and q.question_type='theory';
 return jsonb_build_object('id',s.id,'student_name',s.student_name,'reg_number',s.reg_number,'theory_score',s.theory_score,'theory_feedback',s.theory_feedback,'questions',qs);
end $$;

create or replace function public.eg_grade_theory(p_teacher_code text,p_password text,p_submission_id uuid,p_score numeric,p_feedback text,p_release boolean default false)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare t public.eg_teachers; s public.eg_submissions; maxscore numeric;
begin
 select * into t from public.eg_teachers where teacher_code=upper(regexp_replace(trim(coalesce(p_teacher_code,'')),'\s','','g'));
 if not found or t.password_hash<>crypt(coalesce(p_password,''),t.password_hash) then raise exception 'Teacher credentials are incorrect'; end if;
 select * into s from public.eg_submissions where id=p_submission_id;
 if not found or not exists(select 1 from public.eg_tests x where x.id=s.test_id and x.teacher_id=t.id) then raise exception 'Submission not found in your workspace'; end if;
 select coalesce(sum(marks),0) into maxscore from public.eg_questions where test_id=s.test_id and question_type='theory';
 if p_score<0 or p_score>maxscore or p_score<>trunc(p_score) then raise exception 'Theory score must be a whole number between 0 and %',maxscore; end if;
 update public.eg_submissions set score=score+p_score::int,theory_score=p_score,theory_feedback=left(coalesce(p_feedback,''),4000),theory_pending=false,reviewed_at=now(),released=coalesce(p_release,false) where id=p_submission_id;
 return true;
end $$;
revoke all on function public.eg_teacher_submission_detail(text,text,uuid) from public;
revoke all on function public.eg_grade_theory(text,text,uuid,numeric,text,boolean) from public;
grant execute on function public.eg_teacher_submission_detail(text,text,uuid) to anon,authenticated;
grant execute on function public.eg_grade_theory(text,text,uuid,numeric,text,boolean) to anon,authenticated;
