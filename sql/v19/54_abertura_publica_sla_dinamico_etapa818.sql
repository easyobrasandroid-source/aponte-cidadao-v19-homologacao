-- V19 Etapa 818: remove exclusivamente verificacao de SLA fixo na abertura publica.
-- O gatilho trg_v19_sla_abertura e public.v19_calcular_sla_horas continuam sendo
-- a unica fonte para prazos por consorcio/tipo/area/classificacao.
-- Sem UPDATE/DELETE em chamados, sem alterar configuracoes, RLS ou V18.
DO $patch$
DECLARE
  original text;
  inicio integer;
  fim integer;
  atualizado text;
BEGIN
  SELECT pg_get_functiondef('public.v19_criar_chamado_publico_privado(uuid,uuid,uuid,text,text,text,text,text,integer,text,text,text,numeric,numeric,text)'::regprocedure)
  INTO original;
  inicio := strpos(original, '-- 12. Exigir os prazos homologados.');
  fim := strpos(original, '-- 13. Histórico da abertura.');
  IF inicio = 0 OR fim <= inicio OR strpos(substring(original from inicio for fim-inicio), 'THEN 48')=0
     OR strpos(substring(original from inicio for fim-inicio), 'ELSE 120')=0 THEN
    RAISE EXCEPTION 'Versao de RPC diferente da esperada; nenhuma mudanca aplicada';
  END IF;
  atualizado := left(original,inicio-1) ||
    '-- 12. Validar apenas que o gatilho calculou SLA positivo.' || chr(10) ||
    '    -- A regra por consorcio, tipo e area e definida no gatilho.' || chr(10) ||
    '    IF v_sla IS NULL OR v_sla <= 0 THEN' || chr(10) ||
    '        RAISE EXCEPTION ''SLA_NAO_CALCULADO'' USING ERRCODE = ''23514'';' || chr(10) ||
    '    END IF;' || chr(10) || chr(10) ||
    '    ' || substring(original from fim);
  EXECUTE atualizado;
END
$patch$;

-- Verificar a definicao apos aplicar: deve conter SLA_NAO_CALCULADO
-- e nao deve conter CASE WHEN v_area = 'Urbana' THEN 48.
