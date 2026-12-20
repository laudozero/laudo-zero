-- =====================================================================
-- LAUDO ZERO - estatísticas das vistorias (tipo, empreendimento e
-- não conformidades), para saber quais empreendimentos e problemas
-- aparecem mais.
--
-- Cole este arquivo inteiro no SQL Editor do Supabase e clique em Run.
-- Pode ser executado de novo sem erro. Rode DEPOIS do acesso.sql.
--
-- O que o app grava ao gerar o PDF (e só isso):
--   * tipo de vistoria (entrega_novo, entrega_usado,
--     locacao_entrada ou locacao_saida)
--   * nome do empreendimento/endereço digitado na tela de dados
--   * lista das não conformidades: ambiente, item e status
--     (ressalva ou nao_conforme), sem comentários e sem fotos
--   * quantos itens foram avaliados no total
-- Nome do cliente, unidade, comentários e fotos NÃO são enviados.
-- =====================================================================

-- Colunas novas na tabela que já existe
alter table vistorias_iniciadas add column if not exists tipo text;
alter table vistorias_iniciadas add column if not exists empreendimento text;
alter table vistorias_iniciadas add column if not exists nao_conformidades jsonb not null default '[]'::jsonb;
alter table vistorias_iniciadas add column if not exists itens_avaliados integer;
alter table vistorias_iniciadas add column if not exists finalizada_em timestamptz;

-- ---------------------------------------------------------------------
-- Função: registrar_estatisticas
-- Só grava se o e-mail + código conferirem E a vistoria tiver sido
-- iniciada por esse acesso (o crédito já foi descontado antes).
-- Chamar de novo para a mesma vistoria apenas atualiza os dados.
-- ---------------------------------------------------------------------
create or replace function registrar_estatisticas(
  p_email text,
  p_codigo text,
  p_vistoria text,
  p_tipo text,
  p_empreendimento text,
  p_nao_conformidades jsonb,
  p_itens_avaliados integer
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_email      text := lower(btrim(coalesce(p_email, '')));
  v_transacao  text := upper(regexp_replace(coalesce(p_codigo, ''), '\s', '', 'g'));
  v_vistoria   text := btrim(coalesce(p_vistoria, ''));
  v_tipo       text := btrim(coalesce(p_tipo, ''));
  v_lista      jsonb := '[]'::jsonb;
  a            acessos%rowtype;
begin
  if v_tipo not in ('entrega_novo', 'entrega_usado', 'locacao_entrada', 'locacao_saida') then
    return jsonb_build_object('ok', false, 'motivo', 'tipo_invalido');
  end if;

  select * into a from acessos
   where transacao = v_transacao and email = v_email;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'nao_encontrado');
  end if;

  -- Mantém só ambiente/item/status de cada não conformidade (máx. 200),
  -- descartando qualquer outro campo que venha no JSON.
  if jsonb_typeof(p_nao_conformidades) = 'array' then
    select coalesce(jsonb_agg(
             jsonb_build_object(
               'ambiente', left(coalesce(elem ->> 'ambiente', ''), 60),
               'item',     left(coalesce(elem ->> 'item', ''), 60),
               'status',   elem ->> 'status'
             )
           ), '[]'::jsonb)
      into v_lista
      from (
        select elem
          from jsonb_array_elements(p_nao_conformidades) as elem
         where elem ->> 'status' in ('ressalva', 'nao_conforme')
         limit 200
      ) s;
  end if;

  update vistorias_iniciadas
     set tipo = v_tipo,
         empreendimento = left(btrim(coalesce(p_empreendimento, '')), 200),
         nao_conformidades = v_lista,
         itens_avaliados = greatest(0, least(coalesce(p_itens_avaliados, 0), 1000)),
         finalizada_em = now()
   where acesso_id = a.id and vistoria_codigo = v_vistoria;

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'vistoria_nao_iniciada');
  end if;

  return jsonb_build_object('ok', true, 'nao_conformidades', jsonb_array_length(v_lista));
end;
$$;

-- ---------------------------------------------------------------------
-- Consultas prontas (views). Só você, no painel do Supabase, enxerga.
-- ---------------------------------------------------------------------

-- Quais empreendimentos aparecem mais (e quantos problemas por vistoria)
create or replace view estatisticas_por_empreendimento as
select
  lower(btrim(empreendimento)) as empreendimento,
  count(*) as vistorias,
  sum(jsonb_array_length(nao_conformidades)) as nao_conformidades,
  round(avg(jsonb_array_length(nao_conformidades)), 1) as media_por_vistoria,
  max(finalizada_em) as ultima_vistoria
from vistorias_iniciadas
where finalizada_em is not null and btrim(coalesce(empreendimento, '')) <> ''
group by lower(btrim(empreendimento))
order by vistorias desc, nao_conformidades desc;

-- Quais problemas aparecem mais
create or replace view estatisticas_por_problema as
select
  elem ->> 'item' as item,
  elem ->> 'status' as status,
  count(*) as ocorrencias
from vistorias_iniciadas,
     jsonb_array_elements(nao_conformidades) as elem
where finalizada_em is not null
group by elem ->> 'item', elem ->> 'status'
order by ocorrencias desc;

-- Vistorias por tipo
create or replace view estatisticas_por_tipo as
select
  tipo,
  count(*) as vistorias,
  sum(jsonb_array_length(nao_conformidades)) as nao_conformidades
from vistorias_iniciadas
where finalizada_em is not null
group by tipo
order by vistorias desc;

-- ---------------------------------------------------------------------
-- Segurança: o app (chave pública) só pode chamar a função acima.
-- Tabelas e views ficam fechadas para a chave pública.
-- ---------------------------------------------------------------------
revoke all on function registrar_estatisticas(text, text, text, text, text, jsonb, integer) from public;
grant execute on function registrar_estatisticas(text, text, text, text, text, jsonb, integer) to anon, authenticated;

revoke all on estatisticas_por_empreendimento from anon, authenticated;
revoke all on estatisticas_por_problema from anon, authenticated;
revoke all on estatisticas_por_tipo from anon, authenticated;

-- =====================================================================
-- Como consultar depois (SQL Editor):
--   select * from estatisticas_por_empreendimento;
--   select * from estatisticas_por_problema;
--   select * from estatisticas_por_tipo;
-- Detalhe de uma vistoria:
--   select vistoria_codigo, tipo, empreendimento, itens_avaliados,
--          nao_conformidades, finalizada_em
--     from vistorias_iniciadas
--    where finalizada_em is not null
--    order by finalizada_em desc;
-- =====================================================================
