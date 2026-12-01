-- Les comptes privés acceptent les nouveaux messages uniquement sous forme de demande.
-- Le destinataire doit accepter l'invitation avant que la conversation soit ouverte.
create or replace function public.musea_create_conversation(
  p_kind text,
  p_title text,
  p_description text,
  p_participant_ids uuid[]
)
returns uuid
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_id uuid;
  v_target uuid;
  v_count integer;
  v_profile record;
begin
  if v_user is null then raise exception 'Connexion nécessaire.'; end if;
  if p_kind not in ('dm','project') then raise exception 'Type de conversation invalide.'; end if;
  if p_participant_ids is null then raise exception 'Choisis au moins un participant.'; end if;
  select count(distinct participant_id) into v_count
  from unnest(p_participant_ids) as u(participant_id)
  where participant_id is not null and participant_id<>v_user;
  if v_count<1 or v_count>8 then raise exception 'Choisis entre 1 et 8 autres participants.'; end if;
  if p_kind='dm' and v_count<>1 then raise exception 'Une conversation privée nécessite exactement un destinataire.'; end if;
  if p_kind='project' and (char_length(trim(coalesce(p_title,'')))<2 or char_length(p_title)>70) then
    raise exception 'Le projet doit avoir un titre de 2 à 70 caractères.';
  end if;
  if char_length(coalesce(p_description,''))>500 then raise exception 'La description est trop longue.'; end if;
  if exists (
    select 1 from public.user_blocks ub
    where ub.blocker_id=any(array_append(p_participant_ids,v_user))
      and ub.blocked_id=any(array_append(p_participant_ids,v_user))
  ) then raise exception 'Une invitation est impossible lorsqu’un blocage existe entre des participants.'; end if;

  for v_target in
    select distinct participant_id from unnest(p_participant_ids) as u(participant_id)
    where participant_id is not null and participant_id<>v_user
  loop
    select is_private,allow_messages_from_non_followers,allow_project_invites
      into v_profile from public.profiles where id=v_target;
    if not found then raise exception 'Un profil sélectionné est introuvable.'; end if;
    if p_kind='dm' and not coalesce(v_profile.is_private,false)
       and not coalesce(v_profile.allow_messages_from_non_followers,false) then
      raise exception 'Cette personne n’accepte pas les demandes de message pour le moment.';
    end if;
    if p_kind='project' and not coalesce(v_profile.allow_project_invites,true) then
      raise exception 'Un des créateurs sélectionnés n’accepte pas les invitations de projet.'; end if;
  end loop;

  insert into public.conversations(kind,title,project_description,created_by)
  values(p_kind,case when p_kind='project' then trim(p_title) else null end,coalesce(p_description,''),v_user)
  returning id into v_id;

  insert into public.conversation_members(conversation_id,user_id,role,status,invited_by,joined_at)
  values(v_id,v_user,'owner','accepted',v_user,now());

  insert into public.conversation_members(conversation_id,user_id,role,status,invited_by)
  select v_id,participant_id,'member','invited',v_user
  from (select distinct unnest(p_participant_ids) as participant_id) ids
  where participant_id is not null and participant_id<>v_user;
  return v_id;
end;
$$;
revoke all on function public.musea_create_conversation(text,text,text,uuid[]) from public,anon;
grant execute on function public.musea_create_conversation(text,text,text,uuid[]) to authenticated;
