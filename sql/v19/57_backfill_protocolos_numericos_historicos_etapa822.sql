-- V19 etapa 822: padronizar os protocolos historicos sem alterar identificadores.
-- DDMMYYYY + 5 digitos em ordem original de abertura (America/Sao_Paulo),
-- sequencia global aos consorcios, respeitando numeros ja reservados.
-- Transacao atomica com verificacao de integridade de todos os outros campos.
BEGIN;
SET LOCAL lock_timeout='8s';
SET LOCAL statement_timeout='90s';

-- Bloqueia aberturas concorrentes apenas durante a atribuicao dos aliases.
LOCK TABLE public.chamados IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.v19_protocolo_sequencia_diaria IN ACCESS EXCLUSIVE MODE;

-- Protege todas as colunas, inclusive status de arquivamento, datas e UUID.
CREATE TEMP TABLE v19_822_antes ON COMMIT DROP AS
SELECT count(*)::bigint AS total,
  md5(string_agg((to_jsonb(c)-'protocolo_numerico')::text, '|' ORDER BY c.id)) AS assinatura
FROM public.chamados c;

CREATE TEMP TABLE v19_822_plano ON COMMIT DROP AS
WITH pendentes AS (
  SELECT c.id,
    (c.created_at AT TIME ZONE 'America/Sao_Paulo')::date AS dia,
    row_number() OVER (
      PARTITION BY (c.created_at AT TIME ZONE 'America/Sao_Paulo')::date
      ORDER BY c.created_at, c.id
    )::integer AS ordem
  FROM public.chamados c
  WHERE c.protocolo_numerico IS NULL
), datas AS (
  SELECT DISTINCT dia FROM pendentes
), reservas AS (
  SELECT d.dia,
    greatest(
      coalesce((SELECT max(right(c.protocolo_numerico,5)::integer)
        FROM public.chamados c
        WHERE c.protocolo_numerico IS NOT NULL
          AND (c.created_at AT TIME ZONE 'America/Sao_Paulo')::date=d.dia),0),
      coalesce((SELECT s.ultimo_numero
        FROM public.v19_protocolo_sequencia_diaria s
        WHERE s.data_local=d.dia),0)
    ) AS reservado
  FROM datas d
)
SELECT p.id, p.dia,
  (r.reservado+p.ordem)::integer AS numero,
  to_char(p.dia,'DDMMYYYY') ||
    lpad((r.reservado+p.ordem)::text,5,'0') AS codigo
FROM pendentes p
JOIN reservas r ON r.dia=p.dia;

DO $validar_plano$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_temp.v19_822_plano
    WHERE numero<1 OR numero>99999 OR codigo !~ '^[0-9]{13}$') THEN
    RAISE EXCEPTION 'V19_822_LIMITE_OU_FORMATO_INVALIDO';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_temp.v19_822_plano p
      JOIN public.chamados c ON c.protocolo_numerico=p.codigo) THEN
    RAISE EXCEPTION 'V19_822_COLISAO_PROTOCOLO_EXISTENTE';
  END IF;
  IF (SELECT count(*) FROM pg_temp.v19_822_plano) <>
     (SELECT count(*) FROM public.chamados WHERE protocolo_numerico IS NULL) THEN
    RAISE EXCEPTION 'V19_822_PLANO_INCOMPLETO';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger
     WHERE tgrelid='public.chamados'::regclass
       AND tgname='v19_bloquear_mutacao_arquivado'
       AND tgenabled='O') THEN
    RAISE EXCEPTION 'V19_822_GUARDA_ARQUIVADOS_INESPERADA';
  END IF;
END $validar_plano$;

-- Exclusivamente na transacao protegida por ACCESS EXCLUSIVE, suspende
-- a guarda de arquivados para atribuir apenas o alias, inclusive a 2 arquivados.
-- A guarda e reativada ANTES do COMMIT; erro implica ROLLBACK automatico.
ALTER TABLE public.chamados DISABLE TRIGGER v19_bloquear_mutacao_arquivado;

UPDATE public.chamados c SET protocolo_numerico=p.codigo
FROM pg_temp.v19_822_plano p WHERE c.id=p.id
  AND c.protocolo_numerico IS NULL;

ALTER TABLE public.chamados ENABLE TRIGGER v19_bloquear_mutacao_arquivado;

INSERT INTO public.v19_protocolo_sequencia_diaria(data_local,ultimo_numero)
SELECT dia,max(numero) FROM pg_temp.v19_822_plano GROUP BY dia
ON CONFLICT(data_local) DO UPDATE
SET ultimo_numero=greatest(
 public.v19_protocolo_sequencia_diaria.ultimo_numero,
 excluded.ultimo_numero
);

DO $validar_resultado$
BEGIN
  IF (SELECT count(*) FROM public.chamados) <>
     (SELECT total FROM pg_temp.v19_822_antes) THEN
    RAISE EXCEPTION 'V19_822_CONTAGEM_ALTERADA';
  END IF;
  IF (SELECT md5(string_agg((to_jsonb(c)-'protocolo_numerico')::text,
       '|' ORDER BY c.id)) FROM public.chamados c) IS DISTINCT FROM
     (SELECT assinatura FROM pg_temp.v19_822_antes) THEN
    RAISE EXCEPTION 'V19_822_OUTROS_CAMPOS_ALTERADOS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.chamados
    WHERE protocolo_numerico IS NULL OR
      protocolo_numerico !~ '^[0-9]{13}$' OR
      left(protocolo_numerico,8) <>
        to_char(created_at AT TIME ZONE 'America/Sao_Paulo','DDMMYYYY')) THEN
    RAISE EXCEPTION 'V19_822_COBERTURA_OU_DATA_INVALIDA';
  END IF;
  IF (SELECT count(*) FROM public.chamados) <>
     (SELECT count(DISTINCT protocolo_numerico) FROM public.chamados) THEN
    RAISE EXCEPTION 'V19_822_PROTOCOLOS_DUPLICADOS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.chamados c
    LEFT JOIN public.v19_protocolo_sequencia_diaria s
      ON s.data_local=(c.created_at AT TIME ZONE 'America/Sao_Paulo')::date
    WHERE s.ultimo_numero < right(c.protocolo_numerico,5)::integer
       OR s.ultimo_numero IS NULL) THEN
    RAISE EXCEPTION 'V19_822_CONTADOR_DIARIO_INCONSISTENTE';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger
     WHERE tgrelid='public.chamados'::regclass
       AND tgname='v19_bloquear_mutacao_arquivado'
       AND tgenabled='O') THEN
    RAISE EXCEPTION 'V19_822_GUARDA_NAO_REATIVADA';
  END IF;
END $validar_resultado$;

COMMIT;
