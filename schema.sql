-- ====================================================================
-- CICSA COMEDOR — Esquema de base de datos (Supabase / PostgreSQL)
-- Ejecutar en: Supabase Dashboard → SQL Editor → New Query → Run
-- ====================================================================

-- Empleados (acceso por número de empleado; teléfono opcional)
CREATE TABLE IF NOT EXISTS empleados (
    telefono        VARCHAR PRIMARY KEY,        -- Teléfono real o clave interna emp_<hex del número de empleado> para altas web sin teléfono.
    nombre          TEXT    NOT NULL,
    numero_empleado VARCHAR UNIQUE NOT NULL,
    activo          BOOLEAN DEFAULT true,
    -- Asignación que entrega RRHH. Sirve de valor por defecto al pedir:
    -- el empleado puede cubrir otro turno sin que esto cambie.
    zona_default    VARCHAR,                   -- zona_vdc | zona_refris
    turno_default   VARCHAR,                   -- turno_a | turno_b
    creado_en       TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Si la tabla ya existía sin estas columnas, ejecutar:
ALTER TABLE empleados ADD COLUMN IF NOT EXISTS zona_default  VARCHAR;
ALTER TABLE empleados ADD COLUMN IF NOT EXISTS turno_default VARCHAR;
CREATE INDEX IF NOT EXISTS idx_empleados_numero ON empleados (numero_empleado);

-- Menús diarios (3 opciones fijas + 3 variables)
CREATE TABLE IF NOT EXISTS menus (
    fecha     DATE PRIMARY KEY,                 -- YYYY-MM-DD. Una fila por día.
    fija_a    TEXT NOT NULL,
    fija_b    TEXT NOT NULL,
    fija_c    TEXT NOT NULL,
    var_1     TEXT NOT NULL,
    var_2     TEXT NOT NULL,
    var_3     TEXT NOT NULL,
    creado_en TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Pedidos (un registro por empleado por día)
CREATE TABLE IF NOT EXISTS pedidos (
    id                BIGSERIAL PRIMARY KEY,
    fecha_menu        DATE    NOT NULL REFERENCES menus(fecha) ON DELETE CASCADE,
    empleado_telefono VARCHAR NOT NULL REFERENCES empleados(telefono) ON DELETE CASCADE,
    opcion_id         VARCHAR NOT NULL,          -- fija_a|fija_b|fija_c|var_1|var_2|var_3
    opcion_texto      TEXT    NOT NULL,          -- nombre del platillo (respaldo histórico)
    zona              VARCHAR,                   -- zona_vdc | zona_refris
    turno             VARCHAR,                   -- turno_a | turno_b
    creado_en         TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    CONSTRAINT unico_pedido_por_dia UNIQUE (fecha_menu, empleado_telefono)
);

-- Si la tabla ya existía sin estas columnas, ejecutar:
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS zona  VARCHAR;
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS turno VARCHAR;

-- El teléfono es la llave primaria del empleado y a veces hay que corregirlo
-- (dedo al capturar, cambio de número). Con ON UPDATE CASCADE los pedidos
-- siguen al empleado solos y se conserva su historial; sin esto la única
-- salida sería borrarlo y recrearlo, y el ON DELETE CASCADE se llevaría todos
-- sus pedidos. Idempotente: se puede volver a correr sin romper nada.
DO $$
DECLARE nombre_fk TEXT;
BEGIN
  FOR nombre_fk IN
    SELECT DISTINCT con.conname
      FROM pg_constraint con
      JOIN pg_attribute  att ON att.attrelid = con.conrelid
                            AND att.attnum   = ANY (con.conkey)
     WHERE con.conrelid = 'pedidos'::regclass
       AND con.contype  = 'f'
       AND att.attname  = 'empleado_telefono'
  LOOP
    EXECUTE format('ALTER TABLE pedidos DROP CONSTRAINT %I', nombre_fk);
  END LOOP;

  ALTER TABLE pedidos
    ADD CONSTRAINT pedidos_empleado_telefono_fkey
    FOREIGN KEY (empleado_telefono) REFERENCES empleados(telefono)
    ON DELETE CASCADE ON UPDATE CASCADE;
END $$;

-- Confirmación de entrega (se escanea el QR de la etiqueta al entregar).
-- entregado_en guarda la hora REAL del escaneo, no la de sincronización:
-- el reparto ocurre sin señal y los datos suben después.
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entregado_en TIMESTAMP WITH TIME ZONE;
CREATE INDEX IF NOT EXISTS idx_pedidos_entrega ON pedidos (fecha_menu, entregado_en);

-- Motivo que elige el chofer cuando la entrega sale tardía (solo entonces).
-- Se guarda el id del catálogo MOTIVOS_TARDIA de services/menu.js.
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS motivo_tardia VARCHAR;

-- Calificación del platillo. La captura el empleado en la página de pedidos
-- cuando vuelve y su pedido anterior ya fue entregado: si | tal_vez | no
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS rating VARCHAR;

-- ════════════════════════════════════════════════════════════════════
-- EVIDENCIA DE ENTREGA
--
-- El contrato descuenta el 30% del costo de los box lunch "entregados de
-- forma extemporánea", y castiga aparte la cantidad no entregada. Las
-- columnas de aquí abajo existen para poder sostener las dos cosas con algo
-- más que la palabra del repartidor.
-- ════════════════════════════════════════════════════════════════════

-- Dónde se escaneó cada entrega. Es lo que rebate "lo escanearon en ruta":
-- veinte escaneos en un racimo de metros son un reparto en sitio; un rastro
-- que avanza por la carretera es otra cosa muy distinta.
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entrega_lat         DOUBLE PRECISION;
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entrega_lon         DOUBLE PRECISION;
-- Precisión del fix en metros. Se guarda porque una coordenada de ±1500 m
-- parece evidencia y no prueba nada: sin este dato no hay forma de saberlo.
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entrega_precision_m REAL;

-- A quién se le entregó. Sin esto, la comida que el empleado no recogió se
-- registraba como NO ENTREGADA — evidencia en contra del proveedor por algo
-- que sí cocinó y sí llevó. 'empleado' | 'supervisor'
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entregado_a  VARCHAR;
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS recibido_por TEXT;

-- Hora en que el registro llegó al SERVIDOR. No sustituye a entregado_en,
-- que es el momento real del escaneo y se captura sin señal; la acota. Es el
-- único dato de esta tabla que no viene del reloj del repartidor, así que es
-- lo que responde a "le movieron la hora a la tablet". Si la diferencia
-- saliera negativa, es imposible y delata manipulación.
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entrega_recibido_en TIMESTAMP WITH TIME ZONE;

-- Quién abrió la app y consultó el menú de un día, haya pedido o no.
--
-- Sin esto, "no ordenó" tapa dos problemas opuestos: quien miró el menú y no
-- le gustó (problema de cocina) y quien nunca supo que la app existe (problema
-- de difusión). En el arranque del servicio, la segunda es casi siempre la
-- explicación, y no había forma de distinguirlas.
--
-- Se registra al identificarse con el número de empleado. Una fila por persona
-- y fecha de servicio: la primera vez que miró, la última, y cuántas veces.
CREATE TABLE IF NOT EXISTS accesos (
    fecha_menu        DATE    NOT NULL,
    empleado_telefono VARCHAR NOT NULL,
    visto_en          TIMESTAMP WITH TIME ZONE DEFAULT NOW(),  -- la primera
    ultima_vez        TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    veces             INTEGER NOT NULL DEFAULT 1,
    PRIMARY KEY (fecha_menu, empleado_telefono)
);
-- Sin llave foránea a propósito: esta bitácora es de consulta, no de negocio.
-- Un empleado dado de baja no debe llevarse el registro de que sí miraba el
-- menú, y una consulta no puede fallar por integridad referencial.
CREATE INDEX IF NOT EXISTS idx_accesos_fecha ON accesos (fecha_menu);

-- ════════════════════════════════════════════════════════════════════
-- REPARTIDORES
--
-- Antes todos los equipos compartían una sola ENTREGA_KEY, así que una
-- entrega no se podía atribuir a nadie: solo "alguien con la clave". Con dos
-- repartidores trabajando a la vez y una penalización contractual de por
-- medio, eso ya no alcanza.
--
-- La clave la asigna el administrador; el repartidor no crea la suya.
-- ════════════════════════════════════════════════════════════════════
CREATE TABLE IF NOT EXISTS repartidores (
    id             BIGSERIAL PRIMARY KEY,
    nombre         TEXT    NOT NULL,
    -- NUNCA la clave en claro. Formato scrypt$N$r$p$sal$hash (services/sesion.js),
    -- con los parámetros dentro para poder endurecerlos después sin invalidar
    -- las claves ya entregadas.
    clave_hash     TEXT    NOT NULL,
    -- Zonas autorizadas. Un arreglo y no dos banderas porque mañana puede
    -- haber un tercer comedor y la restricción de abajo lo absorbe sola.
    zonas          TEXT[]  NOT NULL DEFAULT '{}',
    activo         BOOLEAN NOT NULL DEFAULT true,
    -- Se sube al restablecer la clave o desactivar al repartidor: cualquier
    -- token emitido antes deja de valer, sin llevar lista de revocados.
    version_sesion INTEGER NOT NULL DEFAULT 1,
    creado_en      TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    actualizado_en TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Solo zonas del catálogo. Sin esto un error de captura deja a alguien con una
-- zona que no existe y sin poder entrar, o peor, entrando a donde no debe.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'repartidores_zonas_validas') THEN
    ALTER TABLE repartidores ADD CONSTRAINT repartidores_zonas_validas
      CHECK (zonas <@ ARRAY['zona_vdc','zona_refris']::TEXT[]);
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_repartidores_activo ON repartidores (activo);

-- Quién confirmó cada entrega. El id sirve para cruzar; el nombre se guarda
-- como fotografía del momento porque un reporte de hace seis meses debe seguir
-- diciendo quién entregó aunque esa persona ya no esté en la plantilla.
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entregado_por_id     BIGINT;
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS entregado_por_nombre TEXT;

-- ON DELETE SET NULL y no CASCADE: borrar a un repartidor jamás debe borrar
-- entregas. Se pierde el vínculo, nunca la evidencia.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pedidos_entregado_por_fkey') THEN
    ALTER TABLE pedidos ADD CONSTRAINT pedidos_entregado_por_fkey
      FOREIGN KEY (entregado_por_id) REFERENCES repartidores(id) ON DELETE SET NULL;
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_pedidos_repartidor ON pedidos (entregado_por_id);

-- Llegada del repartidor al punto de entrega.
--
-- Es el evento que decide la puntualidad, y no el escaneo: repartir 30 box
-- lunch toma diez minutos o más, así que medir comida por comida garantiza
-- que la última siempre salga tarde aunque el vehículo haya llegado a tiempo.
-- El contrato coincide: penaliza "los box lunch entregados de forma
-- extemporánea" en bloque, no por unidad.
CREATE TABLE IF NOT EXISTS llegadas (
    id           BIGSERIAL PRIMARY KEY,
    fecha_menu   DATE    NOT NULL,
    zona         VARCHAR NOT NULL,               -- zona_vdc | zona_refris
    turno        VARCHAR NOT NULL,               -- turno_a | turno_b
    -- Vacío por defecto. El contrato nombra "REFIS 1, 2 y 3": si el reparto
    -- resulta ser tres paradas, cada una se distingue aquí sin migrar nada.
    punto        VARCHAR NOT NULL DEFAULT '',
    llegada_en   TIMESTAMP WITH TIME ZONE NOT NULL,      -- reloj del equipo
    recibido_en  TIMESTAMP WITH TIME ZONE DEFAULT NOW(), -- reloj del servidor
    lat          DOUBLE PRECISION,
    lon          DOUBLE PRECISION,
    precision_m  REAL,
    -- La primera llegada es la buena. Reenviar desde la cola no la mueve.
    CONSTRAINT unica_llegada UNIQUE (fecha_menu, zona, turno, punto)
);
CREATE INDEX IF NOT EXISTS idx_llegadas_fecha ON llegadas (fecha_menu, zona);

-- Puntos de entrega del contrato, contra los que se mide la distancia.
--   ASLA (LZCA): fuera del puerto; clave histórica zona_vdc.
--   REFIS (LZCR): dentro del puerto; clave histórica zona_refris.
-- Las coordenadas NO se ponen a mano desde un mapa: un pin a ojo se va 20 o
-- 30 metros y ese error entra directo en la cifra que se le presenta al
-- cliente. Se capturan paradas en el sitio, con la misma tablet y la misma
-- precisión con la que después se miden las entregas.
CREATE TABLE IF NOT EXISTS puntos_entrega (
    zona           VARCHAR NOT NULL,
    punto          VARCHAR NOT NULL DEFAULT '',
    nombre         TEXT,
    direccion      TEXT,
    lat            DOUBLE PRECISION,
    lon            DOUBLE PRECISION,
    radio_m        INTEGER DEFAULT 150,
    actualizado_en TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    PRIMARY KEY (zona, punto)
);

-- Envíos del menú (registro de a quién se le mandó y su estado)
CREATE TABLE IF NOT EXISTS envios (
    id             BIGSERIAL PRIMARY KEY,
    fecha_menu     DATE    NOT NULL,
    telefono       VARCHAR NOT NULL,
    nombre         TEXT,
    estado         VARCHAR NOT NULL,             -- enviado|fallido|delivered|read|...
    message_id     VARCHAR,                      -- wamid de WhatsApp
    error          TEXT,
    actualizado_en TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    CONSTRAINT unico_envio_por_dia UNIQUE (fecha_menu, telefono)
);
CREATE INDEX IF NOT EXISTS idx_envios_msgid ON envios (message_id);

-- ════════════════════════════════════════════════════════════════════
-- COBERTURAS DEL SEGUNDO TURNO
--
-- Solicitudes grupales que hacen supervisores autorizados cuando personal
-- del primer turno cubre el segundo. Se piden el MISMO día hasta las 14:45,
-- se producen entre las 15:00 y las 16:30. Desde 7/nov/2026 se entregan
-- a las 17:00 en REFIS y a las 18:00 en ASLA.
-- Viven aparte de `pedidos`: una persona puede tener su comida regular y una
-- cobertura el mismo día sin que el UNIQUE de pedidos reemplace ninguna.
-- ════════════════════════════════════════════════════════════════════

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS supervisores_cobertura (
    id                BIGSERIAL PRIMARY KEY,
    empleado_telefono VARCHAR NOT NULL,
    clave_hash        TEXT    NOT NULL,
    activo            BOOLEAN NOT NULL DEFAULT true,
    vigente_desde     DATE    NOT NULL DEFAULT CURRENT_DATE,
    vigente_hasta     DATE,
    version_sesion    INTEGER NOT NULL DEFAULT 1,
    creado_en         TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    actualizado_en    TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    CONSTRAINT supervisores_cobertura_empleado_unico UNIQUE (empleado_telefono),
    CONSTRAINT supervisores_cobertura_empleado_fkey
      FOREIGN KEY (empleado_telefono) REFERENCES empleados(telefono)
      ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT supervisores_cobertura_vigencia_valida
      CHECK (vigente_hasta IS NULL OR vigente_hasta >= vigente_desde)
);

CREATE INDEX IF NOT EXISTS idx_supervisores_cobertura_activo
  ON supervisores_cobertura (activo);

-- Tres opciones de preparación rápida. La fecha es la del MISMO día de
-- entrega; no se mezcla con `menus`, que gobierna los pedidos regulares del
-- próximo día publicado.
CREATE TABLE IF NOT EXISTS menus_cobertura (
    fecha        DATE PRIMARY KEY,
    opcion_1     TEXT NOT NULL,
    opcion_2     TEXT NOT NULL,
    opcion_3     TEXT NOT NULL,
    activo       BOOLEAN NOT NULL DEFAULT true,
    creado_en    TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    actualizado_en TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS solicitudes_cobertura (
    id                          BIGSERIAL PRIMARY KEY,
    folio                       TEXT NOT NULL UNIQUE,
    fecha_servicio              DATE NOT NULL REFERENCES menus_cobertura(fecha),
    supervisor_id               BIGINT NOT NULL REFERENCES supervisores_cobertura(id) ON DELETE RESTRICT,
    supervisor_numero_snapshot  TEXT NOT NULL,
    supervisor_nombre_snapshot  TEXT NOT NULL,
    responsable_telefono        VARCHAR NOT NULL,
    responsable_numero_snapshot TEXT NOT NULL,
    responsable_nombre_snapshot TEXT NOT NULL,
    zona                        VARCHAR NOT NULL,
    turno                       VARCHAR NOT NULL DEFAULT 'turno_b',
    total_porciones             INTEGER NOT NULL DEFAULT 0,
    estado                      VARCHAR NOT NULL DEFAULT 'confirmada',
    entregado_en                TIMESTAMP WITH TIME ZONE,
    creado_en                   TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    actualizado_en              TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    cancelado_en                TIMESTAMP WITH TIME ZONE,
    CONSTRAINT solicitudes_cobertura_responsable_fkey
      FOREIGN KEY (responsable_telefono) REFERENCES empleados(telefono)
      ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT solicitud_cobertura_unica_por_supervisor
      UNIQUE (fecha_servicio, supervisor_id),
    CONSTRAINT solicitudes_cobertura_zona_valida
      CHECK (zona IN ('zona_vdc','zona_refris')),
    CONSTRAINT solicitudes_cobertura_turno_b
      CHECK (turno = 'turno_b'),
    CONSTRAINT solicitudes_cobertura_estado_valido
      CHECK (estado IN ('confirmada','cancelada','entregada')),
    CONSTRAINT solicitudes_cobertura_total_valido
      CHECK (total_porciones >= 0)
);

CREATE INDEX IF NOT EXISTS idx_solicitudes_cobertura_fecha
  ON solicitudes_cobertura (fecha_servicio, zona, estado);

-- Una fila por recipiente. El QR usa `codigo_entrega`, no número+fecha:
-- el mismo empleado puede tener un pedido regular y una cobertura ese día.
CREATE TABLE IF NOT EXISTS solicitudes_cobertura_items (
    id                       BIGSERIAL PRIMARY KEY,
    solicitud_id             BIGINT NOT NULL REFERENCES solicitudes_cobertura(id) ON DELETE CASCADE,
    fecha_servicio           DATE NOT NULL,
    empleado_telefono        VARCHAR NOT NULL,
    empleado_numero_snapshot TEXT NOT NULL,
    empleado_nombre_snapshot TEXT NOT NULL,
    opcion_id                VARCHAR NOT NULL,
    opcion_texto             TEXT NOT NULL,
    codigo_entrega           UUID NOT NULL DEFAULT gen_random_uuid(),
    entregado_en             TIMESTAMP WITH TIME ZONE,
    entrega_recibido_en      TIMESTAMP WITH TIME ZONE,
    entrega_lat              DOUBLE PRECISION,
    entrega_lon              DOUBLE PRECISION,
    entrega_precision_m      REAL,
    entregado_por_id         BIGINT,
    entregado_por_nombre     TEXT,
    receptor_numero          TEXT,
    receptor_nombre          TEXT,
    receptor_discrepante     BOOLEAN NOT NULL DEFAULT false,
    receptor_verificado      BOOLEAN,
    motivo_tardia            VARCHAR,
    creado_en                TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    CONSTRAINT solicitudes_cobertura_item_empleado_fkey
      FOREIGN KEY (empleado_telefono) REFERENCES empleados(telefono)
      ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT solicitudes_cobertura_item_repartidor_fkey
      FOREIGN KEY (entregado_por_id) REFERENCES repartidores(id) ON DELETE SET NULL,
    CONSTRAINT solicitudes_cobertura_item_unico
      UNIQUE (solicitud_id, empleado_telefono),
    CONSTRAINT solicitudes_cobertura_codigo_unico UNIQUE (codigo_entrega),
    CONSTRAINT solicitudes_cobertura_opcion_valida
      CHECK (opcion_id IN ('especial_1','especial_2','especial_3'))
);

CREATE INDEX IF NOT EXISTS idx_cobertura_items_fecha
  ON solicitudes_cobertura_items (fecha_servicio, entregado_en);

-- Guarda o reemplaza la única solicitud consolidada del supervisor para hoy.
-- La función es transaccional: si un empleado no existe, está repetido o ya
-- pertenece a otra cobertura, no queda media solicitud guardada.
CREATE OR REPLACE FUNCTION guardar_solicitud_cobertura(
  p_fecha DATE,
  p_supervisor_id BIGINT,
  p_folio TEXT,
  p_responsable_numero TEXT,
  p_zona VARCHAR,
  p_items JSONB
)
RETURNS TABLE (solicitud_id BIGINT, solicitud_folio TEXT, total INTEGER)
LANGUAGE plpgsql
AS $$
DECLARE
  v_ahora TIMESTAMP;
  v_solicitud_id BIGINT;
  v_supervisor_tel VARCHAR;
  v_supervisor_numero TEXT;
  v_supervisor_nombre TEXT;
  v_responsable_tel VARCHAR;
  v_responsable_numero TEXT;
  v_responsable_nombre TEXT;
  v_menu menus_cobertura%ROWTYPE;
  v_error TEXT;
  v_total INTEGER;
BEGIN
  -- Serializa las ediciones del mismo día para que dos supervisores no puedan
  -- asignar simultáneamente la misma comida a una persona.
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || p_fecha::TEXT));

  v_ahora := timezone('America/Mexico_City', NOW());
  IF v_ahora::DATE <> p_fecha THEN
    RAISE EXCEPTION 'fecha_cobertura_invalida';
  END IF;
  IF v_ahora::TIME >= TIME '14:45' THEN
    RAISE EXCEPTION 'cobertura_cerrada';
  END IF;
  IF p_zona NOT IN ('zona_vdc','zona_refris') THEN
    RAISE EXCEPTION 'zona_invalida';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'sin_alimentos';
  END IF;

  SELECT s.empleado_telefono, e.numero_empleado, e.nombre
    INTO v_supervisor_tel, v_supervisor_numero, v_supervisor_nombre
    FROM supervisores_cobertura s
    JOIN empleados e ON e.telefono = s.empleado_telefono
   WHERE s.id = p_supervisor_id
     AND s.activo = true
     AND e.activo = true
     AND s.vigente_desde <= p_fecha
     AND (s.vigente_hasta IS NULL OR s.vigente_hasta >= p_fecha);
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;

  SELECT telefono, numero_empleado, nombre
    INTO v_responsable_tel, v_responsable_numero, v_responsable_nombre
    FROM empleados
   WHERE numero_empleado = trim(p_responsable_numero) AND activo = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;

  SELECT * INTO v_menu
    FROM menus_cobertura
   WHERE fecha = p_fecha AND activo = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;

  SELECT string_agg(numero, ', ')
    INTO v_error
    FROM (
      SELECT trim(x->>'numero_empleado') AS numero
        FROM jsonb_array_elements(p_items) x
       GROUP BY trim(x->>'numero_empleado')
      HAVING count(*) > 1
    ) repetidos;
  IF v_error IS NOT NULL THEN
    RAISE EXCEPTION 'empleados_repetidos:%', v_error;
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_items) x
     WHERE x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')
  ) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;

  SELECT string_agg(trim(x->>'numero_empleado'), ', ')
    INTO v_error
    FROM jsonb_array_elements(p_items) x
    LEFT JOIN empleados e
      ON e.numero_empleado = trim(x->>'numero_empleado') AND e.activo = true
   WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN
    RAISE EXCEPTION 'empleados_no_encontrados:%', v_error;
  END IF;

  SELECT id INTO v_solicitud_id
    FROM solicitudes_cobertura
   WHERE fecha_servicio = p_fecha AND supervisor_id = p_supervisor_id
   FOR UPDATE;

  SELECT string_agg(e.numero_empleado, ', ')
    INTO v_error
    FROM jsonb_array_elements(p_items) x
    JOIN empleados e ON e.numero_empleado = trim(x->>'numero_empleado')
    JOIN solicitudes_cobertura_items i
      ON i.fecha_servicio = p_fecha AND i.empleado_telefono = e.telefono
    JOIN solicitudes_cobertura s ON s.id = i.solicitud_id
   WHERE s.estado <> 'cancelada'
     AND (v_solicitud_id IS NULL OR s.id <> v_solicitud_id);
  IF v_error IS NOT NULL THEN
    RAISE EXCEPTION 'empleados_ya_asignados:%', v_error;
  END IF;

  IF v_solicitud_id IS NULL THEN
    INSERT INTO solicitudes_cobertura (
      folio, fecha_servicio, supervisor_id,
      supervisor_numero_snapshot, supervisor_nombre_snapshot,
      responsable_telefono, responsable_numero_snapshot,
      responsable_nombre_snapshot, zona, turno, estado
    ) VALUES (
      p_folio, p_fecha, p_supervisor_id,
      v_supervisor_numero, v_supervisor_nombre,
      v_responsable_tel, v_responsable_numero,
      v_responsable_nombre, p_zona, 'turno_b', 'confirmada'
    ) RETURNING id INTO v_solicitud_id;
  ELSE
    IF EXISTS (SELECT 1 FROM solicitudes_cobertura WHERE id = v_solicitud_id AND estado = 'entregada') THEN
      RAISE EXCEPTION 'solicitud_ya_entregada';
    END IF;
    UPDATE solicitudes_cobertura
       SET responsable_telefono = v_responsable_tel,
           responsable_numero_snapshot = v_responsable_numero,
           responsable_nombre_snapshot = v_responsable_nombre,
           zona = p_zona,
           estado = 'confirmada', cancelado_en = NULL,
           actualizado_en = NOW()
     WHERE id = v_solicitud_id;
    DELETE FROM solicitudes_cobertura_items i
     WHERE i.solicitud_id = v_solicitud_id;
  END IF;

  INSERT INTO solicitudes_cobertura_items (
    solicitud_id, fecha_servicio, empleado_telefono,
    empleado_numero_snapshot, empleado_nombre_snapshot,
    opcion_id, opcion_texto
  )
  SELECT v_solicitud_id, p_fecha, e.telefono,
         e.numero_empleado, e.nombre,
         x->>'opcion_id',
         CASE x->>'opcion_id'
           WHEN 'especial_1' THEN v_menu.opcion_1
           WHEN 'especial_2' THEN v_menu.opcion_2
           WHEN 'especial_3' THEN v_menu.opcion_3
         END
    FROM jsonb_array_elements(p_items) x
    JOIN empleados e
      ON e.numero_empleado = trim(x->>'numero_empleado') AND e.activo = true;

  SELECT count(*) INTO v_total
    FROM solicitudes_cobertura_items i
   WHERE i.solicitud_id = v_solicitud_id;
  UPDATE solicitudes_cobertura
     SET total_porciones = v_total, actualizado_en = NOW()
   WHERE id = v_solicitud_id;

  RETURN QUERY
    SELECT s.id, s.folio, s.total_porciones
      FROM solicitudes_cobertura s WHERE s.id = v_solicitud_id;
END;
$$;

-- Índices para acelerar consultas frecuentes
CREATE INDEX IF NOT EXISTS idx_pedidos_fecha ON pedidos (fecha_menu);
CREATE INDEX IF NOT EXISTS idx_empleados_activo ON empleados (activo);

-- ====================================================================
-- DATOS DE PRUEBA (opcional — descomenta para insertar)
-- ====================================================================
-- INSERT INTO empleados (telefono, nombre, numero_empleado) VALUES
--   ('5215512345678', 'Empleado de Prueba', 'EMP001');
--
-- INSERT INTO menus (fecha, fija_a, fija_b, fija_c, var_1, var_2, var_3) VALUES
--   (CURRENT_DATE + 1,
--    'Pechuga a la plancha con arroz',
--    'Ensalada César con pollo',
--    'Bajo en calorías: verduras al vapor',
--    'Enchiladas verdes',
--    'Milanesa de res',
--    'Caldo de pollo');

-- Vigencia del menú especial (publicación atómica por periodo)
-- El menú sigue materializado por día para conservar las referencias de las
-- solicitudes existentes. Estas columnas identifican la publicación por periodo.
ALTER TABLE public.menus_cobertura
  ADD COLUMN IF NOT EXISTS vigencia_desde date,
  ADD COLUMN IF NOT EXISTS vigencia_hasta date,
  ADD COLUMN IF NOT EXISTS periodo_id uuid;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'menus_cobertura_vigencia_valida' AND conrelid = 'public.menus_cobertura'::regclass) THEN
    ALTER TABLE public.menus_cobertura ADD CONSTRAINT menus_cobertura_vigencia_valida CHECK (
      (vigencia_desde IS NULL AND vigencia_hasta IS NULL AND periodo_id IS NULL)
      OR (vigencia_desde IS NOT NULL AND vigencia_hasta IS NOT NULL AND periodo_id IS NOT NULL
          AND vigencia_hasta >= vigencia_desde AND fecha BETWEEN vigencia_desde AND vigencia_hasta)
    );
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS idx_menus_cobertura_periodo ON public.menus_cobertura(periodo_id) WHERE periodo_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.publicar_menu_cobertura_periodo(
  p_desde date, p_hasta date, p_opcion_1 text, p_opcion_2 text, p_opcion_3 text,
  p_activo boolean DEFAULT true, p_periodo_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_id uuid := coalesce(p_periodo_id, gen_random_uuid());
  v_fecha date;
  v_conflicto date;
BEGIN
  IF p_desde IS NULL OR p_hasta IS NULL OR p_hasta < p_desde OR p_hasta-p_desde > 365 THEN
    RAISE EXCEPTION 'vigencia_invalida';
  END IF;
  IF coalesce(trim(p_opcion_1),'')='' OR coalesce(trim(p_opcion_2),'')='' OR coalesce(trim(p_opcion_3),'')='' THEN
    RAISE EXCEPTION 'opciones_incompletas';
  END IF;
  p_opcion_1 := trim(p_opcion_1); p_opcion_2 := trim(p_opcion_2); p_opcion_3 := trim(p_opcion_3);
  IF lower(p_opcion_1)=lower(p_opcion_2) OR lower(p_opcion_1)=lower(p_opcion_3) OR lower(p_opcion_2)=lower(p_opcion_3) THEN
    RAISE EXCEPTION 'opciones_repetidas';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('menus_cobertura_periodos'));
  IF p_periodo_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.menus_cobertura WHERE periodo_id=p_periodo_id) THEN
    RAISE EXCEPTION 'periodo_no_encontrado';
  END IF;
  -- Mismo cerrojo diario que guardar_solicitud_cobertura: publicar y solicitar
  -- no pueden cambiar simultáneamente el menú que confirma un supervisor.
  FOR v_fecha IN
    SELECT dia::date FROM generate_series(p_desde::timestamp,p_hasta::timestamp,interval '1 day') dia
    UNION SELECT fecha FROM public.menus_cobertura WHERE periodo_id=v_id
    ORDER BY 1
  LOOP
    PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || v_fecha::text));
  END LOOP;

  IF EXISTS (SELECT 1 FROM public.menus_cobertura
      WHERE fecha BETWEEN p_desde AND p_hasta AND activo
        AND periodo_id IS NOT NULL AND periodo_id<>v_id) THEN
    RAISE EXCEPTION 'vigencia_solapada';
  END IF;

  SELECT m.fecha INTO v_conflicto
    FROM public.menus_cobertura m
   WHERE EXISTS (SELECT 1 FROM public.solicitudes_cobertura s
                 WHERE s.fecha_servicio=m.fecha AND s.estado<>'cancelada')
     AND (
       (m.fecha BETWEEN p_desde AND p_hasta AND
        (m.opcion_1 IS DISTINCT FROM p_opcion_1 OR m.opcion_2 IS DISTINCT FROM p_opcion_2
         OR m.opcion_3 IS DISTINCT FROM p_opcion_3 OR NOT coalesce(p_activo,true)))
       OR (m.periodo_id=v_id AND m.fecha NOT BETWEEN p_desde AND p_hasta)
     ) ORDER BY m.fecha LIMIT 1;
  IF v_conflicto IS NOT NULL THEN
    RAISE EXCEPTION 'menu_con_solicitudes:%',v_conflicto;
  END IF;

  -- Acortar una vigencia retira solo los días del mismo periodo y nunca borra
  -- referencias ni menús históricos que ya respaldan solicitudes.
  UPDATE public.menus_cobertura
     SET activo=false, periodo_id=NULL, vigencia_desde=NULL, vigencia_hasta=NULL, actualizado_en=now()
   WHERE periodo_id=v_id AND fecha NOT BETWEEN p_desde AND p_hasta;

  INSERT INTO public.menus_cobertura(fecha,opcion_1,opcion_2,opcion_3,activo,vigencia_desde,vigencia_hasta,periodo_id,actualizado_en)
  SELECT dia::date,p_opcion_1,p_opcion_2,p_opcion_3,coalesce(p_activo,true),p_desde,p_hasta,v_id,now()
    FROM generate_series(p_desde::timestamp,p_hasta::timestamp,interval '1 day') dia
  ON CONFLICT(fecha) DO UPDATE SET
    opcion_1=excluded.opcion_1,opcion_2=excluded.opcion_2,opcion_3=excluded.opcion_3,
    activo=excluded.activo,vigencia_desde=excluded.vigencia_desde,vigencia_hasta=excluded.vigencia_hasta,
    periodo_id=excluded.periodo_id,actualizado_en=excluded.actualizado_en;

  RETURN jsonb_build_object('periodo_id',v_id,'fecha_inicio',p_desde,'fecha_final',p_hasta,'dias',p_hasta-p_desde+1,
    'menu',(SELECT to_jsonb(m) FROM public.menus_cobertura m WHERE fecha=p_desde));
END;
$$;
REVOKE ALL ON FUNCTION public.publicar_menu_cobertura_periodo(date,date,text,text,text,boolean,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.publicar_menu_cobertura_periodo(date,date,text,text,text,boolean,uuid) TO service_role;

-- Coberturas por turno (2026-11-07)
-- Conserva las solicitudes previas como turno_b. Menú único por fecha para ambos servicios.
ALTER TABLE public.solicitudes_cobertura DROP CONSTRAINT solicitud_cobertura_unica_por_supervisor;
ALTER TABLE public.solicitudes_cobertura DROP CONSTRAINT solicitudes_cobertura_turno_b;
ALTER TABLE public.solicitudes_cobertura ADD CONSTRAINT solicitud_cobertura_unica_por_turno UNIQUE(fecha_servicio, supervisor_id, turno);
ALTER TABLE public.solicitudes_cobertura ADD CONSTRAINT solicitudes_cobertura_turno_valido CHECK(turno IN ('turno_a','turno_b'));
CREATE OR REPLACE FUNCTION guardar_solicitud_cobertura(
  p_fecha DATE,
  p_supervisor_id BIGINT,
  p_folio TEXT,
  p_responsable_numero TEXT,
  p_zona VARCHAR,
  p_items JSONB,
  p_turno VARCHAR
)
RETURNS TABLE (solicitud_id BIGINT, solicitud_folio TEXT, total INTEGER)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_ahora TIMESTAMP;
  v_solicitud_id BIGINT;
  v_supervisor_tel VARCHAR;
  v_supervisor_numero TEXT;
  v_supervisor_nombre TEXT;
  v_responsable_tel VARCHAR;
  v_responsable_numero TEXT;
  v_responsable_nombre TEXT;
  v_menu menus_cobertura%ROWTYPE;
  v_error TEXT;
  v_total INTEGER;
BEGIN
  -- Serializa las ediciones del mismo día para que dos supervisores no puedan
  -- asignar simultáneamente la misma comida a una persona.
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || p_fecha::TEXT));

  v_ahora := timezone('America/Mexico_City', clock_timestamp());
  IF v_ahora::DATE <> p_fecha THEN
    RAISE EXCEPTION 'fecha_cobertura_invalida';
  END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF v_ahora::TIME >= (CASE WHEN p_turno = 'turno_a' THEN TIME '07:00' ELSE TIME '14:00' END) THEN
    RAISE EXCEPTION 'cobertura_cerrada';
  END IF;
  IF p_zona NOT IN ('zona_vdc','zona_refris') THEN
    RAISE EXCEPTION 'zona_invalida';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'sin_alimentos';
  END IF;

  SELECT s.empleado_telefono, e.numero_empleado, e.nombre
    INTO v_supervisor_tel, v_supervisor_numero, v_supervisor_nombre
    FROM supervisores_cobertura s
    JOIN empleados e ON e.telefono = s.empleado_telefono
   WHERE s.id = p_supervisor_id
     AND s.activo = true
     AND e.activo = true
     AND s.vigente_desde <= p_fecha
     AND (s.vigente_hasta IS NULL OR s.vigente_hasta >= p_fecha);
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;

  SELECT telefono, numero_empleado, nombre
    INTO v_responsable_tel, v_responsable_numero, v_responsable_nombre
    FROM empleados
   WHERE numero_empleado = trim(p_responsable_numero) AND activo = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;

  SELECT * INTO v_menu
    FROM menus_cobertura
   WHERE fecha = p_fecha AND activo = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;

  SELECT string_agg(numero, ', ')
    INTO v_error
    FROM (
      SELECT trim(x->>'numero_empleado') AS numero
        FROM jsonb_array_elements(p_items) x
       GROUP BY trim(x->>'numero_empleado')
      HAVING count(*) > 1
    ) repetidos;
  IF v_error IS NOT NULL THEN
    RAISE EXCEPTION 'empleados_repetidos:%', v_error;
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_items) x
     WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')
  ) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;

  SELECT string_agg(trim(x->>'numero_empleado'), ', ')
    INTO v_error
    FROM jsonb_array_elements(p_items) x
    LEFT JOIN empleados e
      ON e.numero_empleado = trim(x->>'numero_empleado') AND e.activo = true
   WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN
    RAISE EXCEPTION 'empleados_no_encontrados:%', v_error;
  END IF;

  SELECT id INTO v_solicitud_id
    FROM solicitudes_cobertura
   WHERE fecha_servicio = p_fecha AND supervisor_id = p_supervisor_id AND turno = p_turno
   FOR UPDATE;

  SELECT string_agg(e.numero_empleado, ', ')
    INTO v_error
    FROM jsonb_array_elements(p_items) x
    JOIN empleados e ON e.numero_empleado = trim(x->>'numero_empleado')
    JOIN solicitudes_cobertura_items i
      ON i.fecha_servicio = p_fecha AND i.empleado_telefono = e.telefono
    JOIN solicitudes_cobertura s ON s.id = i.solicitud_id
   WHERE s.estado <> 'cancelada' AND s.turno = p_turno
     AND (v_solicitud_id IS NULL OR s.id <> v_solicitud_id);
  IF v_error IS NOT NULL THEN
    RAISE EXCEPTION 'empleados_ya_asignados:%', v_error;
  END IF;

  IF v_solicitud_id IS NULL THEN
    INSERT INTO solicitudes_cobertura (
      folio, fecha_servicio, supervisor_id,
      supervisor_numero_snapshot, supervisor_nombre_snapshot,
      responsable_telefono, responsable_numero_snapshot,
      responsable_nombre_snapshot, zona, turno, estado
    ) VALUES (
      p_folio, p_fecha, p_supervisor_id,
      v_supervisor_numero, v_supervisor_nombre,
      v_responsable_tel, v_responsable_numero,
      v_responsable_nombre, p_zona, p_turno, 'confirmada'
    ) RETURNING id INTO v_solicitud_id;
  ELSE
    IF EXISTS (SELECT 1 FROM solicitudes_cobertura WHERE id = v_solicitud_id AND estado = 'entregada') THEN
      RAISE EXCEPTION 'solicitud_ya_entregada';
    END IF;
    UPDATE solicitudes_cobertura
       SET responsable_telefono = v_responsable_tel,
           responsable_numero_snapshot = v_responsable_numero,
           responsable_nombre_snapshot = v_responsable_nombre,
           zona = p_zona,
           estado = 'confirmada', cancelado_en = NULL,
           actualizado_en = NOW()
     WHERE id = v_solicitud_id;
    DELETE FROM solicitudes_cobertura_items i
     WHERE i.solicitud_id = v_solicitud_id;
  END IF;

  INSERT INTO solicitudes_cobertura_items (
    solicitud_id, fecha_servicio, empleado_telefono,
    empleado_numero_snapshot, empleado_nombre_snapshot,
    opcion_id, opcion_texto
  )
  SELECT v_solicitud_id, p_fecha, e.telefono,
         e.numero_empleado, e.nombre,
         x->>'opcion_id',
         CASE x->>'opcion_id'
           WHEN 'especial_1' THEN v_menu.opcion_1
           WHEN 'especial_2' THEN v_menu.opcion_2
           WHEN 'especial_3' THEN v_menu.opcion_3
         END
    FROM jsonb_array_elements(p_items) x
    JOIN empleados e
      ON e.numero_empleado = trim(x->>'numero_empleado') AND e.activo = true;

  SELECT count(*) INTO v_total
    FROM solicitudes_cobertura_items i
   WHERE i.solicitud_id = v_solicitud_id;
  UPDATE solicitudes_cobertura
     SET total_porciones = v_total, actualizado_en = NOW()
   WHERE id = v_solicitud_id;

  RETURN QUERY
    SELECT s.id, s.folio, s.total_porciones
      FROM solicitudes_cobertura s WHERE s.id = v_solicitud_id;
END;
$$;

-- Compatibilidad con el servidor anterior durante el despliegue: B también cierra a las 14:00.
CREATE OR REPLACE FUNCTION public.guardar_solicitud_cobertura(
 p_fecha date,p_supervisor_id bigint,p_folio text,p_responsable_numero text,p_zona varchar,p_items jsonb
) RETURNS TABLE(solicitud_id bigint,solicitud_folio text,total integer)
LANGUAGE sql SECURITY INVOKER SET search_path = pg_catalog, public AS $$
 SELECT * FROM public.guardar_solicitud_cobertura(p_fecha,p_supervisor_id,p_folio,p_responsable_numero,p_zona,p_items,'turno_b'::varchar);
$$;
CREATE OR REPLACE FUNCTION public.cancelar_solicitud_cobertura(p_supervisor_id bigint,p_fecha date,p_turno varchar)
RETURNS SETOF public.solicitudes_cobertura LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public AS $$
DECLARE v_ahora timestamp;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || p_fecha::text));
 v_ahora := timezone('America/Mexico_City',clock_timestamp());
 IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
 IF v_ahora::date <> p_fecha THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
 IF v_ahora::time >= (CASE WHEN p_turno='turno_a' THEN TIME '07:00' ELSE TIME '14:00' END) THEN RAISE EXCEPTION 'cobertura_cerrada'; END IF;
 RETURN QUERY UPDATE public.solicitudes_cobertura SET estado='cancelada',cancelado_en=now(),actualizado_en=now()
 WHERE supervisor_id=p_supervisor_id AND fecha_servicio=p_fecha AND turno=p_turno AND estado='confirmada' RETURNING *;
END;
$$;
REVOKE ALL ON FUNCTION public.guardar_solicitud_cobertura(date,bigint,text,text,varchar,jsonb,varchar) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.guardar_solicitud_cobertura(date,bigint,text,text,varchar,jsonb) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.cancelar_solicitud_cobertura(bigint,date,varchar) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.guardar_solicitud_cobertura(date,bigint,text,text,varchar,jsonb,varchar) TO service_role;
GRANT EXECUTE ON FUNCTION public.guardar_solicitud_cobertura(date,bigint,text,text,varchar,jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION public.cancelar_solicitud_cobertura(bigint,date,varchar) TO service_role;
NOTIFY pgrst, 'reload schema';


-- Pedidos extraordinarios autorizados desde el panel (7/nov/2026)
-- Alta adicional desde el panel; las funciones de supervisores conservan sus cortes.
ALTER TABLE public.solicitudes_cobertura ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.solicitudes_cobertura_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.solicitudes_cobertura
  ALTER COLUMN supervisor_id DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS origen varchar NOT NULL DEFAULT 'supervisor',
  ADD COLUMN IF NOT EXISTS autorizado_por varchar,
  ADD COLUMN IF NOT EXISTS motivo_autorizacion text,
  ADD COLUMN IF NOT EXISTS entrega_programada_en timestamptz,
  ADD COLUMN IF NOT EXISTS idempotencia uuid UNIQUE;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.solicitudes_cobertura'::regclass AND conname='cobertura_origen_autorizado') THEN
  ALTER TABLE public.solicitudes_cobertura ADD CONSTRAINT cobertura_origen_autorizado CHECK (
    (origen = 'supervisor' AND supervisor_id IS NOT NULL AND autorizado_por IS NULL
      AND motivo_autorizacion IS NULL AND entrega_programada_en IS NULL AND idempotencia IS NULL)
    OR
    (origen = 'extraordinaria' AND supervisor_id IS NULL AND autorizado_por IS NOT NULL
      AND autorizado_por IN ('admin','gerente') AND motivo_autorizacion IS NOT NULL
      AND length(trim(motivo_autorizacion)) BETWEEN 5 AND 500
      AND entrega_programada_en IS NOT NULL AND idempotencia IS NOT NULL)
  );
  END IF;
END; $$;

CREATE OR REPLACE FUNCTION public.autorizar_cobertura_extraordinaria(
  p_fecha date, p_turno varchar, p_zona varchar, p_folio text,
  p_responsable_numero text, p_items jsonb, p_autorizado_por varchar,
  p_motivo text, p_entrega_programada_en timestamptz, p_idempotencia uuid
)
RETURNS SETOF public.solicitudes_cobertura
LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public AS $$
DECLARE
  v_ahora timestamptz := clock_timestamp();
  v_hoy date := timezone('America/Mexico_City',v_ahora)::date;
  v_menu public.menus_cobertura%ROWTYPE;
  v_responsable public.empleados%ROWTYPE;
  v_existente public.solicitudes_cobertura%ROWTYPE;
  v_id bigint;
  v_error text;
  v_items jsonb;
  v_guardados jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || p_fecha::text));
  IF p_fecha IS NULL OR p_fecha <> v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  IF p_autorizado_por IS NULL OR p_autorizado_por NOT IN ('admin','gerente') THEN
    RAISE EXCEPTION 'autorizacion_extraordinaria_invalida';
  END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF p_zona IS NULL OR p_zona NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'zona_invalida'; END IF;
  IF p_motivo IS NULL OR length(trim(p_motivo)) NOT BETWEEN 5 AND 500 THEN
    RAISE EXCEPTION 'motivo_extraordinario_invalido';
  END IF;
  IF p_idempotencia IS NULL THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'sin_alimentos';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',trim(x->>'numero_empleado'),'opcion_id',x->>'opcion_id') ORDER BY trim(x->>'numero_empleado'))
    INTO v_items FROM jsonb_array_elements(p_items) x;
  -- Reintentar una confirmación cuya respuesta se perdió devuelve el mismo folio.
  SELECT * INTO v_existente FROM public.solicitudes_cobertura WHERE idempotencia = p_idempotencia;
  IF FOUND THEN
    SELECT jsonb_agg(jsonb_build_object('numero_empleado',empleado_numero_snapshot,'opcion_id',opcion_id) ORDER BY empleado_numero_snapshot)
      INTO v_guardados FROM public.solicitudes_cobertura_items WHERE solicitud_id = v_existente.id;
    IF v_existente.fecha_servicio IS DISTINCT FROM p_fecha OR v_existente.turno IS DISTINCT FROM p_turno
      OR v_existente.zona IS DISTINCT FROM p_zona OR v_existente.autorizado_por IS DISTINCT FROM p_autorizado_por
      OR v_existente.motivo_autorizacion IS DISTINCT FROM trim(p_motivo)
      OR v_existente.entrega_programada_en IS DISTINCT FROM p_entrega_programada_en
      OR v_existente.responsable_numero_snapshot IS DISTINCT FROM trim(p_responsable_numero)
      OR v_guardados IS DISTINCT FROM v_items THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
    RETURN NEXT v_existente; RETURN;
  END IF;
  -- Se decide la ventana de entrega, sin reabrir el corte general del turno.
  IF p_entrega_programada_en IS NULL OR p_entrega_programada_en <= clock_timestamp()
    OR timezone('America/Mexico_City',p_entrega_programada_en)::date <> v_hoy THEN
    RAISE EXCEPTION 'entrega_extraordinaria_invalida';
  END IF;
  SELECT * INTO v_menu FROM public.menus_cobertura WHERE fecha=p_fecha AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;
  SELECT * INTO v_responsable FROM public.empleados WHERE numero_empleado=trim(p_responsable_numero) AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) x
    WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;
  SELECT string_agg(numero,', ') INTO v_error FROM (
    SELECT trim(x->>'numero_empleado') AS numero FROM jsonb_array_elements(p_items) x
    GROUP BY trim(x->>'numero_empleado') HAVING count(*)>1
  ) repetidos;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_repetidos:%',v_error; END IF;
  SELECT string_agg(coalesce(x->>'numero_empleado','(sin número)'),', ') INTO v_error
    FROM jsonb_array_elements(p_items) x LEFT JOIN public.empleados e
      ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_no_encontrados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.solicitudes_cobertura_items i ON i.empleado_telefono=e.telefono AND i.fecha_servicio=p_fecha
    JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE s.turno=p_turno AND s.estado <> 'cancelada';
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  INSERT INTO public.solicitudes_cobertura (
    folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
    responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,
    origen,autorizado_por,motivo_autorizacion,entrega_programada_en,idempotencia,total_porciones
  ) VALUES (
    p_folio,p_fecha,NULL,p_autorizado_por,CASE WHEN p_autorizado_por='gerente' THEN 'Gerente' ELSE 'Administrador' END,
    v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',
    'extraordinaria',p_autorizado_por,trim(p_motivo),p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items)
  ) RETURNING id INTO v_id;
  INSERT INTO public.solicitudes_cobertura_items (
    solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto
  ) SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
    CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.autorizar_cobertura_extraordinaria(date,varchar,varchar,text,text,jsonb,varchar,text,timestamptz,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.autorizar_cobertura_extraordinaria(date,varchar,varchar,text,text,jsonb,varchar,text,timestamptz,uuid) TO service_role;
NOTIFY pgrst,'reload schema';

-- Confirmación administrativa por lote: backend exclusivo de administrador.
SET LOCAL lock_timeout = '3s';

-- Necesaria para distinguir el mismo lote de otro subconjunto con igual motivo.
-- No guarda teléfonos, nombres ni motivos: solo huella y resultado de la operación.
CREATE TABLE public.entregas_admin_operaciones (
  idempotencia uuid PRIMARY KEY,
  huella text NOT NULL CHECK (huella ~ '^[0-9a-f]{64}$'),
  resultado jsonb NOT NULL,
  confirmado_en timestamptz NOT NULL
);
ALTER TABLE public.entregas_admin_operaciones ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.entregas_admin_operaciones FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT ON public.entregas_admin_operaciones TO service_role;
CREATE POLICY entregas_admin_operaciones_leer ON public.entregas_admin_operaciones
  FOR SELECT TO service_role USING (true);
CREATE POLICY entregas_admin_operaciones_insertar ON public.entregas_admin_operaciones
  FOR INSERT TO service_role WITH CHECK (true);

-- Misma vigencia que GoLunchOperacion.horaEntrega; horario explícito del folio
-- prevalece. Fecha/horario desconocidos se rechazan en vez de adivinarlos.
CREATE FUNCTION public.horario_entregas_admin(p_fecha date,p_turno text,p_zona text,p_programada timestamptz DEFAULT NULL)
RETURNS timestamptz LANGUAGE sql STABLE SECURITY INVOKER SET search_path = '' AS $$
  SELECT CASE
    WHEN p_programada IS NOT NULL THEN CASE WHEN isfinite(p_programada)
      AND timezone('America/Mexico_City',p_programada)::date=p_fecha THEN p_programada END
    WHEN p_turno IN ('turno_a','turno_b') AND (p_fecha<date '2026-11-07' OR p_zona IN ('zona_vdc','zona_refris'))
      THEN (p_fecha + CASE WHEN p_turno='turno_a' THEN time '10:00'
        WHEN p_fecha<date '2026-11-07' THEN time '17:00'
        WHEN p_zona='zona_vdc' THEN time '18:00'
        WHEN p_fecha>=date '2026-11-20' THEN time '17:30' ELSE time '17:00' END) AT TIME ZONE 'America/Mexico_City'
    END;
$$;

-- Única canonicalización para preview y confirmación; el contexto incluye
-- identidad visible del empleado o TODOS los campos del padre de cobertura.
CREATE FUNCTION public.version_entregas_admin(p_comida jsonb,p_contexto jsonb,p_horario timestamptz)
RETURNS text LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path = '' SET timezone = 'UTC' AS $$
  SELECT encode(sha256(convert_to(jsonb_build_array(p_comida,p_contexto,p_horario)::text,'UTF8')),'hex');
$$;

CREATE FUNCTION public.preview_entregas_admin(p_fecha date)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' SET timezone = 'UTC' AS $$
DECLARE v_ahora timestamptz := clock_timestamp(); v_resultado jsonb;
BEGIN
  IF p_fecha IS NULL OR NOT isfinite(p_fecha) THEN RAISE EXCEPTION 'entrada_entregas_invalida'; END IF;
  IF p_fecha>timezone('America/Mexico_City',v_ahora)::date THEN RAISE EXCEPTION 'servicio_futuro'; END IF;
  WITH candidatos AS (
    SELECT 'regular'::text AS tipo,p.id,p.opcion_texto AS platillo,p.zona,p.turno,NULL::text AS folio,
      e.nombre,e.numero_empleado, to_jsonb(p) AS comida,
      jsonb_build_object('nombre',e.nombre,'numero_empleado',e.numero_empleado) AS contexto,
      public.horario_entregas_admin(p.fecha_menu,p.turno,p.zona) AS horario
    FROM public.pedidos p JOIN public.empleados e ON e.telefono=p.empleado_telefono
    WHERE p.fecha_menu=p_fecha AND p.entregado_en IS NULL AND p.no_surtido_en IS NULL AND p.entrega_conciliada_en IS NULL
    UNION ALL
    SELECT 'cobertura',i.id,i.opcion_texto,s.zona,s.turno,s.folio,
      i.empleado_nombre_snapshot,i.empleado_numero_snapshot,to_jsonb(i),to_jsonb(s),
      public.horario_entregas_admin(s.fecha_servicio,s.turno,s.zona,s.entrega_programada_en)
    FROM public.solicitudes_cobertura_items i JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE i.fecha_servicio=p_fecha AND s.fecha_servicio=p_fecha AND s.estado<>'cancelada'
      AND i.entregado_en IS NULL AND i.no_surtido_en IS NULL AND i.entrega_conciliada_en IS NULL
  )
  SELECT jsonb_build_object('fecha',p_fecha,'items',coalesce(jsonb_agg(jsonb_build_object(
    'tipo',tipo,'id',id,'version',public.version_entregas_admin(comida,contexto,horario),
    'nombre',nombre,'numero_empleado',numero_empleado,'platillo',platillo,
    'zona',zona,'turno',turno,'horario',to_char(timezone('America/Mexico_City',horario),'HH24:MI'),'folio',folio
  ) ORDER BY tipo,id) FILTER (WHERE horario<=v_ahora),'[]'::jsonb),
    'total',count(*) FILTER (WHERE horario<=v_ahora),
    'futuras',count(*) FILTER (WHERE horario>v_ahora),
    'sin_horario',count(*) FILTER (WHERE horario IS NULL)) INTO v_resultado FROM candidatos;
  RETURN v_resultado;
END;
$$;

CREATE FUNCTION public.confirmar_entregas_admin(
  p_fecha date,p_items jsonb,p_motivo text,p_confirmado boolean,p_idempotencia uuid
) RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' SET timezone = 'UTC' SET lock_timeout = '3s' AS $$
DECLARE
  v_items jsonb; v_huella text; v_operacion public.entregas_admin_operaciones%ROWTYPE;
  v_seleccion record; v_regular public.pedidos%ROWTYPE;
  v_item public.solicitudes_cobertura_items%ROWTYPE; v_padre public.solicitudes_cobertura%ROWTYPE;
  v_padres bigint[]; v_contexto jsonb; v_comida jsonb; v_horario timestamptz;
  v_ahora timestamptz; v_resultado jsonb; v_regulares integer; v_coberturas integer;
BEGIN
  IF p_fecha IS NULL OR NOT isfinite(p_fecha) OR p_confirmado IS DISTINCT FROM true OR p_idempotencia IS NULL
    OR p_motivo IS NULL OR length(btrim(p_motivo)) NOT BETWEEN 10 AND 500 OR p_motivo ~ '[[:cntrl:]]'
    OR p_items IS NULL OR jsonb_typeof(p_items)<>'array' THEN RAISE EXCEPTION 'entrada_entregas_invalida'; END IF;
  IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 1000 THEN RAISE EXCEPTION 'entrada_entregas_invalida'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_items) x WHERE jsonb_typeof(x)<>'object'
    OR coalesce(x->>'tipo','') NOT IN ('regular','cobertura')
    OR coalesce(x->>'id','') !~ '^[1-9][0-9]{0,15}$'
    OR coalesce(x->>'version','') !~ '^[0-9a-f]{64}$') THEN RAISE EXCEPTION 'entrada_entregas_invalida'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_items) x WHERE (x->>'id')::bigint>9007199254740991)
    OR (SELECT count(DISTINCT (x->>'tipo',(x->>'id')::bigint)) FROM jsonb_array_elements(p_items) x)<>jsonb_array_length(p_items)
    THEN RAISE EXCEPTION 'entrada_entregas_invalida'; END IF;
  SELECT jsonb_agg(jsonb_build_object('tipo',x->>'tipo','id',(x->>'id')::bigint,'version',x->>'version')
    ORDER BY x->>'tipo',(x->>'id')::bigint) INTO v_items FROM jsonb_array_elements(p_items) x;
  v_huella:=encode(sha256(convert_to(jsonb_build_object('fecha',p_fecha,'items',v_items,
    'motivo',btrim(p_motivo),'confirmado',true,'autor','Administrador')::text,'UTF8')),'hex');
  PERFORM pg_advisory_xact_lock(hashtextextended('entregas-admin:'||p_idempotencia::text,0));
  SELECT * INTO v_operacion FROM public.entregas_admin_operaciones WHERE idempotencia=p_idempotencia;
  IF FOUND THEN
    IF v_operacion.huella<>v_huella THEN RAISE EXCEPTION 'idempotencia_entrega_invalida'; END IF;
    RETURN v_operacion.resultado || jsonb_build_object('reintentada',true);
  END IF;
  -- Comparte el candado de altas/cambios/cancelaciones de lotes de cobertura.
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(v_items) x WHERE x->>'tipo'='cobertura') THEN
    PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||p_fecha::text));
  END IF;
  -- Orden estable: empleados (identidad/cascadas), padres por id, todos sus
  -- recipientes por padre/id (incluidos no seleccionados) y regulares por id.
  PERFORM e.telefono FROM public.empleados e WHERE e.telefono IN (
    SELECT p.empleado_telefono FROM public.pedidos p JOIN jsonb_to_recordset(v_items) x(tipo text,id bigint,version text)
      ON x.tipo='regular' AND p.id=x.id) ORDER BY e.telefono FOR SHARE;
  SELECT array_agg(DISTINCT i.solicitud_id ORDER BY i.solicitud_id) INTO v_padres
    FROM public.solicitudes_cobertura_items i JOIN jsonb_to_recordset(v_items) x(tipo text,id bigint,version text)
      ON x.tipo='cobertura' AND i.id=x.id;
  PERFORM s.id FROM public.solicitudes_cobertura s WHERE s.id=ANY(v_padres) ORDER BY s.id FOR UPDATE;
  PERFORM i.id FROM public.solicitudes_cobertura_items i WHERE i.solicitud_id=ANY(v_padres)
    ORDER BY i.solicitud_id,i.id FOR UPDATE;
  PERFORM p.id FROM public.pedidos p JOIN jsonb_to_recordset(v_items) x(tipo text,id bigint,version text)
    ON x.tipo='regular' AND p.id=x.id ORDER BY p.id FOR UPDATE OF p;
  v_ahora:=clock_timestamp();
  IF p_fecha>timezone('America/Mexico_City',v_ahora)::date THEN RAISE EXCEPTION 'servicio_futuro'; END IF;
  -- Primero validar TODO. Cualquier excepción revierte el lote completo.
  FOR v_seleccion IN SELECT * FROM jsonb_to_recordset(v_items) x(tipo text,id bigint,version text) LOOP
    IF v_seleccion.tipo='regular' THEN
      SELECT * INTO v_regular FROM public.pedidos WHERE id=v_seleccion.id;
      IF NOT FOUND THEN RAISE EXCEPTION 'comida_no_encontrada'; END IF;
      IF v_regular.fecha_menu<>p_fecha THEN RAISE EXCEPTION 'fecha_servicio_actualizada'; END IF;
      SELECT jsonb_build_object('nombre',e.nombre,'numero_empleado',e.numero_empleado) INTO v_contexto
        FROM public.empleados e WHERE e.telefono=v_regular.empleado_telefono;
      v_comida:=to_jsonb(v_regular);
      v_horario:=public.horario_entregas_admin(v_regular.fecha_menu,v_regular.turno,v_regular.zona);
    ELSE
      SELECT * INTO v_item FROM public.solicitudes_cobertura_items WHERE id=v_seleccion.id;
      IF NOT FOUND THEN RAISE EXCEPTION 'comida_no_encontrada'; END IF;
      IF NOT coalesce(v_item.solicitud_id=ANY(v_padres),false) THEN RAISE EXCEPTION 'version_entrega_actualizada'; END IF;
      SELECT * INTO v_padre FROM public.solicitudes_cobertura WHERE id=v_item.solicitud_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'comida_no_encontrada'; END IF;
      IF v_padre.estado='cancelada' THEN RAISE EXCEPTION 'solicitud_cancelada'; END IF;
      IF v_item.fecha_servicio<>p_fecha OR v_padre.fecha_servicio<>p_fecha THEN RAISE EXCEPTION 'fecha_servicio_actualizada'; END IF;
      v_comida:=to_jsonb(v_item); v_contexto:=to_jsonb(v_padre);
      v_horario:=public.horario_entregas_admin(v_padre.fecha_servicio,v_padre.turno,v_padre.zona,v_padre.entrega_programada_en);
    END IF;
    IF v_horario IS NULL THEN RAISE EXCEPTION 'horario_invalido'; END IF;
    IF v_horario>v_ahora THEN RAISE EXCEPTION 'servicio_futuro'; END IF;
    IF v_comida->>'no_surtido_en' IS NOT NULL OR v_comida->>'entregado_en' IS NOT NULL
      OR v_comida->>'entrega_conciliada_en' IS NOT NULL THEN RAISE EXCEPTION 'comida_no_pendiente'; END IF;
    IF public.version_entregas_admin(v_comida,v_contexto,v_horario) IS DISTINCT FROM v_seleccion.version THEN
      RAISE EXCEPTION 'version_entrega_actualizada';
    END IF;
  END LOOP;
  UPDATE public.pedidos p SET entrega_conciliada_en=v_ahora,entrega_conciliada_por='Administrador',entrega_conciliacion_motivo=btrim(p_motivo)
    FROM jsonb_to_recordset(v_items) x(tipo text,id bigint,version text) WHERE x.tipo='regular' AND p.id=x.id;
  GET DIAGNOSTICS v_regulares = ROW_COUNT;
  UPDATE public.solicitudes_cobertura_items i SET entrega_conciliada_en=v_ahora,entrega_conciliada_por='Administrador',entrega_conciliacion_motivo=btrim(p_motivo)
    FROM jsonb_to_recordset(v_items) x(tipo text,id bigint,version text) WHERE x.tipo='cobertura' AND i.id=x.id;
  GET DIAGNOSTICS v_coberturas = ROW_COUNT;
  UPDATE public.solicitudes_cobertura s SET estado='entregada',actualizado_en=v_ahora WHERE s.id=ANY(v_padres) AND s.estado='confirmada'
    AND EXISTS(SELECT 1 FROM public.solicitudes_cobertura_items i WHERE i.solicitud_id=s.id AND i.no_surtido_en IS NULL
      AND (i.entregado_en IS NOT NULL OR i.entrega_conciliada_en IS NOT NULL))
    AND NOT EXISTS(SELECT 1 FROM public.solicitudes_cobertura_items i WHERE i.solicitud_id=s.id
      AND (i.no_surtido_en IS NOT NULL OR (i.entregado_en IS NULL AND i.entrega_conciliada_en IS NULL)));
  v_resultado:=jsonb_build_object('ok',true,'registradas',v_regulares+v_coberturas,'regulares',v_regulares,'coberturas',v_coberturas);
  INSERT INTO public.entregas_admin_operaciones(idempotencia,huella,resultado,confirmado_en)
    VALUES(p_idempotencia,v_huella,v_resultado,v_ahora);
  RETURN v_resultado;
END;
$$;
REVOKE ALL ON FUNCTION public.horario_entregas_admin(date,text,text,timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.version_entregas_admin(jsonb,jsonb,timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.preview_entregas_admin(date) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.confirmar_entregas_admin(date,jsonb,text,boolean,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.horario_entregas_admin(date,text,text,timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.version_entregas_admin(jsonb,jsonb,timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.preview_entregas_admin(date) TO service_role;
GRANT EXECUTE ON FUNCTION public.confirmar_entregas_admin(date,jsonb,text,boolean,uuid) TO service_role;
NOTIFY pgrst,'reload schema';

-- Publicaciones de la portada de Glovis
begin;
set local lock_timeout = '3s';
create table if not exists public.glovis_publicaciones (
  id uuid primary key default gen_random_uuid(),
  tipo text not null check (tipo in ('Promoción','Noticia','Nuevo platillo')),
  titulo text not null check (length(trim(titulo)) between 1 and 90),
  descripcion text not null default '' check (length(descripcion) <= 400),
  imagen text check (imagen = 'chef' or (length(imagen) <= 650000 and imagen like '/9j/%')),
  tiene_imagen boolean generated always as (imagen is not null) stored,
  inicio date not null,
  fin date check (fin >= inicio),
  activa boolean not null default false,
  destacada boolean not null default false,
  vistas bigint not null default 0,
  actualizado timestamptz not null default now()
);
alter table public.glovis_publicaciones enable row level security;
revoke all on public.glovis_publicaciones from public, anon, authenticated;
grant select, insert, update on public.glovis_publicaciones to service_role;

create or replace function public.glovis_vista_publicacion(p_id uuid, p_fecha date)
returns void language sql security invoker set search_path = '' as $$
  update public.glovis_publicaciones set vistas = vistas + 1
  where id = p_id and activa and inicio <= p_fecha and (fin is null or fin >= p_fecha);
$$;
revoke all on function public.glovis_vista_publicacion(uuid,date) from public, anon, authenticated;
grant execute on function public.glovis_vista_publicacion(uuid,date) to service_role;

insert into public.glovis_publicaciones (id,tipo,titulo,descripcion,imagen,inicio,activa,destacada)
values ('cc7889a6-b88b-4f02-8cd6-e23ad1cd8f56','Nuevo platillo','Ensalada del Chef',
'Lechugas mixtas, carnes frías, queso rallado y rebanadas de huevo duro.',
'chef','2026-12-15',true,true) on conflict (id) do nothing;
commit;

-- Clics diarios del botón de Facebook en la campaña de Glovis
begin;
set local lock_timeout = '3s';
create table if not exists public.glovis_clics_facebook (
  campana timestamptz not null,
  fecha date not null,
  clics bigint not null default 0 check (clics >= 0),
  primary key (campana, fecha)
);
alter table public.glovis_clics_facebook enable row level security;
revoke all on public.glovis_clics_facebook from public, anon, authenticated;
grant select, insert, update on public.glovis_clics_facebook to service_role;

create or replace function public.glovis_registrar_clic_facebook(p_campana timestamptz, p_fecha date)
returns void language sql security invoker set search_path = '' as $$
  insert into public.glovis_clics_facebook as totales (campana, fecha, clics)
  values (p_campana, p_fecha, 1)
  on conflict (campana, fecha) do update set clics = totales.clics + 1;
$$;
revoke all on function public.glovis_registrar_clic_facebook(timestamptz,date) from public, anon, authenticated;
grant execute on function public.glovis_registrar_clic_facebook(timestamptz,date) to service_role;
commit;
notify pgrst, 'reload schema';

-- v112 · Requiere las migraciones de lotes y menú semanal de coberturas.
BEGIN;
-- Solo operaciones del supervisor. Las excepciones administrativas usan otra función.

CREATE OR REPLACE FUNCTION public.guardar_lote_cobertura_supervisor(
  p_supervisor_id bigint,p_fecha date,p_turno varchar,p_zona varchar,p_folio text,
  p_responsable_numero text,p_items jsonb,p_entrega_programada_en timestamptz,
  p_idempotencia uuid,p_solicitud_id bigint DEFAULT NULL,p_version timestamptz DEFAULT NULL
) RETURNS SETOF public.solicitudes_cobertura
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE
  v_ahora timestamptz;
  v_hoy date;
  v_super public.supervisores_cobertura%ROWTYPE;
  v_empleado public.empleados%ROWTYPE;
  v_responsable public.empleados%ROWTYPE;
  v_menu public.menus_cobertura%ROWTYPE;
  v_s public.solicitudes_cobertura%ROWTYPE;
  v_id bigint;
  v_items jsonb;
  v_guardados jsonb;
  v_limite timestamptz;
  v_error text;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||p_fecha::text));
  v_ahora:=clock_timestamp(); v_hoy:=timezone('America/Mexico_City',v_ahora)::date;
  IF p_fecha IS NULL OR p_fecha<>v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  SELECT * INTO v_super FROM public.supervisores_cobertura WHERE id=p_supervisor_id AND activo=true
    AND vigente_desde<=p_fecha AND (vigente_hasta IS NULL OR vigente_hasta>=p_fecha);
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;
  SELECT * INTO v_empleado FROM public.empleados WHERE telefono=v_super.empleado_telefono AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF p_zona IS NULL OR p_zona NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'zona_invalida'; END IF;
  IF p_idempotencia IS NULL THEN RAISE EXCEPTION 'idempotencia_cobertura_invalida'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items)=0 THEN RAISE EXCEPTION 'sin_alimentos'; END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',trim(x->>'numero_empleado'),'opcion_id',x->>'opcion_id') ORDER BY trim(x->>'numero_empleado'))
    INTO v_items FROM jsonb_array_elements(p_items) x;
  IF p_solicitud_id IS NULL THEN
    SELECT * INTO v_s FROM public.solicitudes_cobertura WHERE idempotencia=p_idempotencia FOR UPDATE;
    IF FOUND AND (v_s.supervisor_id IS DISTINCT FROM p_supervisor_id OR v_s.origen<>'supervisor') THEN
      RAISE EXCEPTION 'idempotencia_cobertura_invalida';
    END IF;
  ELSE
    SELECT * INTO v_s FROM public.solicitudes_cobertura
      WHERE id=p_solicitud_id AND supervisor_id=p_supervisor_id AND origen='supervisor' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'solicitud_cobertura_no_encontrada'; END IF;
  END IF;
  IF v_s.id IS NOT NULL THEN
    IF v_s.fecha_servicio<>p_fecha THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
    SELECT jsonb_agg(jsonb_build_object('numero_empleado',empleado_numero_snapshot,'opcion_id',opcion_id) ORDER BY empleado_numero_snapshot)
      INTO v_guardados FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id;
    -- Un reintento tras perder la respuesta recupera el mismo folio, incluso
    -- si el reloj ya cruzó el límite; jamás vuelve a insertar ni cambia datos.
    IF v_s.estado<>'cancelada' AND v_s.turno=p_turno AND v_s.zona=p_zona
      AND v_s.entrega_programada_en IS NOT DISTINCT FROM p_entrega_programada_en
      AND v_s.responsable_numero_snapshot=trim(p_responsable_numero) AND v_guardados=v_items THEN
      RETURN NEXT v_s; RETURN;
    END IF;
    IF p_solicitud_id IS NULL THEN RAISE EXCEPTION 'idempotencia_cobertura_invalida'; END IF;
    -- Serializa también contra el escaneo de las etiquetas del mismo folio.
    PERFORM id FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id FOR UPDATE;
    IF v_s.estado<>'confirmada' OR EXISTS(SELECT 1 FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id AND entregado_en IS NOT NULL) THEN
      RAISE EXCEPTION 'solicitud_ya_entregada';
    END IF;
    IF v_s.actualizado_en IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'version_cobertura_desactualizada'; END IF;
    v_limite:=coalesce(v_s.entrega_programada_en,
      (p_fecha+CASE WHEN v_s.turno='turno_a' THEN time '10:00' WHEN v_s.zona='zona_vdc' THEN time '18:00' ELSE time '17:00' END) AT TIME ZONE 'America/Mexico_City');
    IF v_limite<v_ahora+interval '2 hours' THEN RAISE EXCEPTION 'anticipacion_cobertura_insuficiente'; END IF;
  END IF;
  IF p_entrega_programada_en IS NULL OR p_entrega_programada_en<v_ahora+interval '2 hours'
    OR timezone('America/Mexico_City',p_entrega_programada_en)::date<>p_fecha THEN
    RAISE EXCEPTION 'anticipacion_cobertura_insuficiente';
  END IF;
  SELECT * INTO v_menu FROM public.menus_cobertura WHERE fecha=p_fecha AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;
  -- En altas p_version es la versión del menú; en edición es la del folio.
  IF v_s.id IS NULL THEN
    IF p_version IS NULL OR p_version IS DISTINCT FROM v_menu.actualizado_en THEN
      RAISE EXCEPTION 'menu_cobertura_desactualizado';
    END IF;
  ELSE
    v_menu.opcion_1:=v_s.menu_snapshot->>'opcion_1';
    v_menu.opcion_2:=v_s.menu_snapshot->>'opcion_2';
    v_menu.opcion_3:=v_s.menu_snapshot->>'opcion_3';
  END IF;
  SELECT * INTO v_responsable FROM public.empleados WHERE numero_empleado=trim(p_responsable_numero) AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_items) x WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;
  SELECT string_agg(numero,', ') INTO v_error FROM (
    SELECT trim(x->>'numero_empleado') AS numero FROM jsonb_array_elements(p_items) x
    GROUP BY trim(x->>'numero_empleado') HAVING count(*)>1) r;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_repetidos:%',v_error; END IF;
  SELECT string_agg(coalesce(x->>'numero_empleado','(sin número)'),', ') INTO v_error
    FROM jsonb_array_elements(p_items) x LEFT JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true
    WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_no_encontrados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.solicitudes_cobertura_items i ON i.empleado_telefono=e.telefono AND i.fecha_servicio=p_fecha
    JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE s.turno=p_turno AND s.estado<>'cancelada' AND (v_s.id IS NULL OR s.id<>v_s.id);
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  -- Volver a leer el reloj tras los bloqueos. Rige el primer corte entre ambos turnos.
  v_ahora := clock_timestamp();
  IF v_ahora >= ((v_hoy + CASE WHEN p_turno='turno_a' OR v_s.turno='turno_a' THEN time '07:00' ELSE time '14:00' END)
                 AT TIME ZONE 'America/Mexico_City') THEN
    RAISE EXCEPTION 'cobertura_cerrada';
  END IF;
  IF v_s.id IS NULL THEN
    INSERT INTO public.solicitudes_cobertura(folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
      responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,entrega_programada_en,idempotencia,total_porciones)
    VALUES(p_folio,p_fecha,p_supervisor_id,v_empleado.numero_empleado,v_empleado.nombre,
      v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items))
    RETURNING id INTO v_id;
  ELSE
    v_id:=v_s.id;
    UPDATE public.solicitudes_cobertura SET responsable_telefono=v_responsable.telefono,
      responsable_numero_snapshot=v_responsable.numero_empleado,responsable_nombre_snapshot=v_responsable.nombre,
      zona=p_zona,turno=p_turno,entrega_programada_en=p_entrega_programada_en,idempotencia=coalesce(idempotencia,p_idempotencia),
      total_porciones=jsonb_array_length(p_items),actualizado_en=clock_timestamp() WHERE id=v_id;
    DELETE FROM public.solicitudes_cobertura_items i WHERE i.solicitud_id=v_id AND NOT EXISTS(
      SELECT 1 FROM jsonb_array_elements(p_items) x WHERE trim(x->>'numero_empleado')=i.empleado_numero_snapshot);
  END IF;
  INSERT INTO public.solicitudes_cobertura_items(solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto)
    SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
      CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true
    ON CONFLICT(solicitud_id,empleado_telefono) DO UPDATE SET opcion_id=excluded.opcion_id,opcion_texto=excluded.opcion_texto;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancelar_lote_cobertura_supervisor(p_supervisor_id bigint,p_solicitud_id bigint,p_version timestamptz)
RETURNS SETOF public.solicitudes_cobertura LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE v_s public.solicitudes_cobertura%ROWTYPE; v_hoy date; v_ahora timestamptz; v_entrega timestamptz;
BEGIN
  v_hoy:=timezone('America/Mexico_City',clock_timestamp())::date;
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||v_hoy::text)); v_ahora:=clock_timestamp();
  IF NOT EXISTS(SELECT 1 FROM public.supervisores_cobertura s JOIN public.empleados e ON e.telefono=s.empleado_telefono
    WHERE s.id=p_supervisor_id AND s.activo=true AND e.activo=true AND s.vigente_desde<=v_hoy AND (s.vigente_hasta IS NULL OR s.vigente_hasta>=v_hoy)) THEN
    RAISE EXCEPTION 'supervisor_no_autorizado';
  END IF;
  SELECT * INTO v_s FROM public.solicitudes_cobertura WHERE id=p_solicitud_id AND supervisor_id=p_supervisor_id AND origen='supervisor' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'solicitud_cobertura_no_encontrada'; END IF;
  IF v_s.estado='cancelada' THEN RETURN NEXT v_s; RETURN; END IF;
  IF v_s.fecha_servicio<>v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  PERFORM id FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id FOR UPDATE;
  IF v_s.estado<>'confirmada' OR EXISTS(SELECT 1 FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id AND entregado_en IS NOT NULL) THEN RAISE EXCEPTION 'solicitud_ya_entregada'; END IF;
  IF v_s.actualizado_en IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'version_cobertura_desactualizada'; END IF;
  v_entrega:=coalesce(v_s.entrega_programada_en,
    (v_hoy+CASE WHEN v_s.turno='turno_a' THEN time '10:00' WHEN v_s.zona='zona_vdc' THEN time '18:00' ELSE time '17:00' END) AT TIME ZONE 'America/Mexico_City');
  IF v_entrega<v_ahora+interval '2 hours' THEN RAISE EXCEPTION 'anticipacion_cobertura_insuficiente'; END IF;
  -- Volver a leer el reloj tras los bloqueos. Rige el primer corte entre ambos turnos.
  v_ahora := clock_timestamp();
  IF v_ahora >= ((v_hoy + CASE WHEN v_s.turno='turno_a' THEN time '07:00' ELSE time '14:00' END)
                 AT TIME ZONE 'America/Mexico_City') THEN
    RAISE EXCEPTION 'cobertura_cerrada';
  END IF;
  RETURN QUERY UPDATE public.solicitudes_cobertura SET estado='cancelada',cancelado_en=v_ahora,actualizado_en=v_ahora WHERE id=v_s.id RETURNING *;
END;
$$;

REVOKE ALL ON FUNCTION public.guardar_lote_cobertura_supervisor(bigint,date,varchar,varchar,text,text,jsonb,timestamptz,uuid,bigint,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.guardar_lote_cobertura_supervisor(bigint,date,varchar,varchar,text,text,jsonb,timestamptz,uuid,bigint,timestamptz) TO service_role;
REVOKE ALL ON FUNCTION public.cancelar_lote_cobertura_supervisor(bigint,bigint,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cancelar_lote_cobertura_supervisor(bigint,bigint,timestamptz) TO service_role;
COMMIT;

-- v113: autorizaciones de cobertura
BEGIN;
-- Aplicar después del corte v112. Las solicitudes no son pedidos de cocina.
CREATE TABLE public.glovis_bandeja (
  fecha date NOT NULL,
  telefono varchar NOT NULL REFERENCES public.empleados(telefono) ON UPDATE CASCADE,
  zona text NOT NULL CHECK (zona IN ('zona_vdc','zona_refris')),
  opcion text NOT NULL CHECK (opcion IN ('especial_1','especial_2','especial_3')),
  platillo text NOT NULL,
  menu_version timestamptz NOT NULL,
  revision uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  estado text NOT NULL DEFAULT 'pendiente' CHECK (estado IN ('pendiente','aprobada','rechazada')),
  supervisor_id bigint REFERENCES public.supervisores_cobertura(id),
  folio_id bigint REFERENCES public.solicitudes_cobertura(id),
  registrado_en timestamptz NOT NULL DEFAULT clock_timestamp(),
  resuelto_en timestamptz,
  PRIMARY KEY(fecha,telefono)
);
ALTER TABLE public.glovis_bandeja ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.glovis_bandeja FROM PUBLIC,anon,authenticated;
GRANT SELECT,INSERT,UPDATE ON public.glovis_bandeja TO service_role;
CREATE INDEX glovis_bandeja_folio ON public.glovis_bandeja(folio_id);

-- Incluye extraordinarias y revalidación de filas conservadas al editar un lote.
CREATE FUNCTION public.glovis_validar_cobertura() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
DECLARE s public.solicitudes_cobertura%ROWTYPE;
BEGIN
  SELECT * INTO STRICT s FROM public.solicitudes_cobertura WHERE id=NEW.solicitud_id;
  IF s.origen='supervisor' AND s.supervisor_numero_snapshot='10129'
     AND NEW.empleado_numero_snapshot='10129' AND EXISTS (
       SELECT FROM public.supervisores_cobertura a JOIN public.empleados e ON e.telefono=a.empleado_telefono
       WHERE a.id=s.supervisor_id AND a.activo AND e.activo AND e.numero_empleado='10129'
         AND e.telefono=NEW.empleado_telefono AND a.vigente_desde<=s.fecha_servicio
         AND (a.vigente_hasta IS NULL OR a.vigente_hasta>=s.fecha_servicio)
     ) THEN RETURN NEW; END IF;
  IF EXISTS (SELECT FROM public.pedidos WHERE fecha_menu=s.fecha_servicio
      AND empleado_telefono=NEW.empleado_telefono AND turno=s.turno) THEN
    RAISE EXCEPTION 'regular_mismo_turno:%',NEW.empleado_numero_snapshot;
  END IF;
  IF s.turno='turno_b' AND EXISTS (SELECT FROM public.glovis_bandeja b
    WHERE b.fecha=s.fecha_servicio AND b.telefono=NEW.empleado_telefono AND b.estado='pendiente'
    AND clock_timestamp() < (b.fecha+time '14:00') AT TIME ZONE 'America/Mexico_City') THEN
    RAISE EXCEPTION 'requiere_autorizacion:%',NEW.empleado_numero_snapshot;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.glovis_validar_cobertura() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER glovis_validar_cobertura BEFORE INSERT OR UPDATE OF empleado_telefono,solicitud_id,opcion_id
ON public.solicitudes_cobertura_items FOR EACH ROW EXECUTE FUNCTION public.glovis_validar_cobertura();

CREATE FUNCTION public.glovis_cobertura_b(p_accion text,p_datos jsonb,p_supervisor_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE
  dia date := timezone('America/Mexico_City',clock_timestamp())::date;
  ahora timestamptz;
  limite timestamptz := (dia+time '14:00') AT TIME ZONE 'America/Mexico_City';
  cierre timestamptz := (dia+time '13:30') AT TIME ZONE 'America/Mexico_City';
  m public.menus_cobertura%ROWTYPE;
  e public.empleados%ROWTYPE;
  b public.glovis_bandeja%ROWTYPE;
  area text := p_datos->>'zona';
  opcion_id text := p_datos->>'opcion';
  plato text;
  lista jsonb;
  lote public.solicitudes_cobertura%ROWTYPE;
  regular boolean;
  asignado boolean;
  seleccion jsonb := p_datos->'revisiones';
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||dia::text));
  ahora:=clock_timestamp();
  IF timezone('America/Mexico_City',ahora)::date<>dia THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  SELECT * INTO m FROM public.menus_cobertura WHERE fecha=dia AND activo FOR SHARE;
  IF p_accion IN ('consultar','solicitar') THEN
    SELECT * INTO e FROM public.empleados WHERE activo AND numero_empleado=p_datos->>'numero_empleado'
      AND numero_empleado ~ '^[0-9]+$';
    IF NOT FOUND THEN RAISE EXCEPTION 'empleado_inactivo'; END IF;
    SELECT * INTO b FROM public.glovis_bandeja WHERE fecha=dia AND telefono=e.telefono;
    regular:=EXISTS(SELECT FROM public.pedidos WHERE fecha_menu=dia AND empleado_telefono=e.telefono AND turno='turno_b');
    asignado:=EXISTS(SELECT FROM public.solicitudes_cobertura_items i JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
      WHERE i.fecha_servicio=dia AND i.empleado_telefono=e.telefono AND s.turno='turno_b' AND s.estado<>'cancelada');
    IF p_accion='solicitar' THEN
      IF clock_timestamp()>=cierre THEN RAISE EXCEPTION 'cobertura_cerrada'; END IF;
      IF regular THEN RAISE EXCEPTION 'regular_mismo_turno:%',e.numero_empleado; END IF;
      IF asignado THEN RAISE EXCEPTION 'empleados_ya_asignados:%',e.numero_empleado; END IF;
      IF b.estado<>'pendiente' OR b.revision::text IS DISTINCT FROM p_datos->>'revision' THEN RAISE EXCEPTION 'bandeja_cambio'; END IF;
      IF m.fecha IS NULL OR m.actualizado_en IS DISTINCT FROM (p_datos->>'menu_version')::timestamptz THEN RAISE EXCEPTION 'menu_cobertura_desactualizado'; END IF;
      plato:=CASE opcion_id WHEN 'especial_1' THEN m.opcion_1 WHEN 'especial_2' THEN m.opcion_2 WHEN 'especial_3' THEN m.opcion_3 END;
      IF nullif(trim(plato),'') IS NULL OR coalesce(area,'') NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'opcion_especial_invalida'; END IF;
      INSERT INTO public.glovis_bandeja(fecha,telefono,zona,opcion,platillo,menu_version)
        VALUES(dia,e.telefono,area,opcion_id,plato,m.actualizado_en)
        ON CONFLICT(fecha,telefono) DO UPDATE SET zona=excluded.zona,opcion=excluded.opcion,platillo=excluded.platillo,
          menu_version=excluded.menu_version,revision=gen_random_uuid(),registrado_en=clock_timestamp()
        RETURNING * INTO b;
    END IF;
    RETURN jsonb_build_object('fecha',dia,'nombre',e.nombre,'menu',jsonb_build_array(m.opcion_1,m.opcion_2,m.opcion_3),
      'menu_version',m.actualizado_en,'revision',b.revision,'zona',b.zona,'opcion',b.opcion,'platillo',b.platillo,
      'editable',ahora<cierre AND m.fecha IS NOT NULL AND NOT regular AND NOT asignado AND coalesce(b.estado,'pendiente')='pendiente',
      'estado',CASE WHEN asignado THEN 'Confirmada en cocina' WHEN b.estado='aprobada' THEN 'Cancelada'
        WHEN regular THEN 'Ya tienes un pedido regular en turno B' WHEN b.estado='rechazada' THEN 'Rechazada'
        WHEN b.estado='pendiente' AND ahora>=limite THEN 'Vencida sin autorización'
        WHEN b.menu_version IS DISTINCT FROM m.actualizado_en AND b.estado='pendiente' THEN 'Menú modificado. Revisa tu selección'
        WHEN b.estado='pendiente' THEN 'Pendiente de autorización' WHEN ahora>=cierre THEN 'Solicitudes cerradas'
        WHEN m.fecha IS NULL THEN 'Menú aún no disponible' ELSE 'Sin solicitud' END);
  END IF;

  IF NOT EXISTS(SELECT FROM public.supervisores_cobertura a JOIN public.empleados u ON u.telefono=a.empleado_telefono
    WHERE a.id=p_supervisor_id AND a.activo AND u.activo AND u.numero_empleado='10129'
      AND a.vigente_desde<=dia AND (a.vigente_hasta IS NULL OR a.vigente_hasta>=dia)) THEN
    RAISE EXCEPTION 'supervisor_no_autorizado';
  END IF;
  IF p_accion='bandeja' THEN
    SELECT jsonb_agg(jsonb_build_object('revision',q.revision,'zona',q.zona,'platillo',q.platillo,
      'numero',u.numero_empleado,'nombre',u.nombre,'problema',CASE WHEN NOT u.activo THEN 'Inactivo'
        WHEN r.id IS NOT NULL THEN 'Pedido regular' WHEN q.menu_version IS DISTINCT FROM m.actualizado_en THEN 'Menú modificado' END)
      ORDER BY q.zona,q.platillo,u.nombre) INTO lista
      FROM public.glovis_bandeja q JOIN public.empleados u ON u.telefono=q.telefono
      LEFT JOIN public.pedidos r ON r.empleado_telefono=q.telefono AND r.fecha_menu=dia AND r.turno='turno_b'
      WHERE q.fecha=dia AND q.estado='pendiente';
    RETURN jsonb_build_object('cerrada',ahora>=limite,'filas',coalesce(lista,'[]'::jsonb),
      'folios',(SELECT jsonb_agg(DISTINCT folio_id) FROM public.glovis_bandeja WHERE fecha=dia AND folio_id IS NOT NULL));
  END IF;
  IF ahora>=limite THEN RAISE EXCEPTION 'cobertura_cerrada'; END IF;
  IF p_accion NOT IN ('aprobar','rechazar') OR p_accion IS NULL OR coalesce(jsonb_array_length(seleccion),0)=0 THEN RAISE EXCEPTION 'sin_alimentos'; END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',u.numero_empleado,'opcion_id',q.opcion)) INTO lista
    FROM public.glovis_bandeja q JOIN public.empleados u ON u.telefono=q.telefono
    WHERE q.fecha=dia AND q.zona=area AND q.estado='pendiente' AND seleccion ? q.revision::text
      AND (p_accion='rechazar' OR (u.activo AND q.menu_version=m.actualizado_en));
  IF jsonb_array_length(lista) IS DISTINCT FROM jsonb_array_length(seleccion) THEN RAISE EXCEPTION 'bandeja_cambio'; END IF;
  UPDATE public.glovis_bandeja SET estado=CASE WHEN p_accion='aprobar' THEN 'aprobada' ELSE 'rechazada' END,
    supervisor_id=p_supervisor_id,resuelto_en=clock_timestamp()
    WHERE fecha=dia AND zona=area AND estado='pendiente' AND seleccion ? revision::text;
  IF p_accion='aprobar' THEN
    IF EXISTS (SELECT FROM public.glovis_bandeja q JOIN public.pedidos r
        ON r.empleado_telefono=q.telefono AND r.fecha_menu=q.fecha AND r.turno='turno_b'
        WHERE q.fecha=dia AND seleccion ? q.revision::text) THEN
      RAISE EXCEPTION 'bandeja_cambio';
    END IF;
    SELECT * INTO STRICT lote FROM public.guardar_lote_cobertura_supervisor(p_supervisor_id,dia,'turno_b',area::varchar,
      'CE-'||to_char(dia,'YYYYMMDD')||'-'||upper(left(gen_random_uuid()::text,8)),'10129',lista,
      (dia+CASE WHEN area='zona_vdc' THEN time '18:00' ELSE time '17:30' END) AT TIME ZONE 'America/Mexico_City',
      gen_random_uuid(),NULL,m.actualizado_en);
    UPDATE public.glovis_bandeja SET folio_id=lote.id WHERE fecha=dia AND seleccion ? revision::text;
  END IF;
  RETURN jsonb_build_object('folio',lote.folio,'total',jsonb_array_length(lista));
END;
$$;
REVOKE ALL ON FUNCTION public.glovis_cobertura_b(text,jsonb,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.glovis_cobertura_b(text,jsonb,bigint) TO service_role;

CREATE OR REPLACE FUNCTION public.guardar_lote_cobertura_supervisor(
  p_supervisor_id bigint,p_fecha date,p_turno varchar,p_zona varchar,p_folio text,
  p_responsable_numero text,p_items jsonb,p_entrega_programada_en timestamptz,
  p_idempotencia uuid,p_solicitud_id bigint DEFAULT NULL,p_version timestamptz DEFAULT NULL
) RETURNS SETOF public.solicitudes_cobertura
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE
  v_ahora timestamptz;
  v_hoy date;
  v_super public.supervisores_cobertura%ROWTYPE;
  v_empleado public.empleados%ROWTYPE;
  v_responsable public.empleados%ROWTYPE;
  v_menu public.menus_cobertura%ROWTYPE;
  v_s public.solicitudes_cobertura%ROWTYPE;
  v_id bigint;
  v_items jsonb;
  v_guardados jsonb;
  v_limite timestamptz;
  v_error text;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:'||p_fecha::text));
  v_ahora:=clock_timestamp(); v_hoy:=timezone('America/Mexico_City',v_ahora)::date;
  IF p_fecha IS NULL OR p_fecha<>v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  SELECT * INTO v_super FROM public.supervisores_cobertura WHERE id=p_supervisor_id AND activo=true
    AND vigente_desde<=p_fecha AND (vigente_hasta IS NULL OR vigente_hasta>=p_fecha);
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;
  SELECT * INTO v_empleado FROM public.empleados WHERE telefono=v_super.empleado_telefono AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'supervisor_no_autorizado'; END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF p_zona IS NULL OR p_zona NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'zona_invalida'; END IF;
  IF p_idempotencia IS NULL THEN RAISE EXCEPTION 'idempotencia_cobertura_invalida'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items)=0 THEN RAISE EXCEPTION 'sin_alimentos'; END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',trim(x->>'numero_empleado'),'opcion_id',x->>'opcion_id') ORDER BY trim(x->>'numero_empleado'))
    INTO v_items FROM jsonb_array_elements(p_items) x;
  IF p_solicitud_id IS NULL THEN
    SELECT * INTO v_s FROM public.solicitudes_cobertura WHERE idempotencia=p_idempotencia FOR UPDATE;
    IF FOUND AND (v_s.supervisor_id IS DISTINCT FROM p_supervisor_id OR v_s.origen<>'supervisor') THEN
      RAISE EXCEPTION 'idempotencia_cobertura_invalida';
    END IF;
  ELSE
    SELECT * INTO v_s FROM public.solicitudes_cobertura
      WHERE id=p_solicitud_id AND supervisor_id=p_supervisor_id AND origen='supervisor' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'solicitud_cobertura_no_encontrada'; END IF;
  END IF;
  IF v_s.id IS NOT NULL THEN
    IF v_s.fecha_servicio<>p_fecha THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
    SELECT jsonb_agg(jsonb_build_object('numero_empleado',empleado_numero_snapshot,'opcion_id',opcion_id) ORDER BY empleado_numero_snapshot)
      INTO v_guardados FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id;
    -- Un reintento tras perder la respuesta recupera el mismo folio, incluso
    -- si el reloj ya cruzó el límite; jamás vuelve a insertar ni cambia datos.
    IF v_s.estado<>'cancelada' AND v_s.turno=p_turno AND v_s.zona=p_zona
      AND v_s.entrega_programada_en IS NOT DISTINCT FROM p_entrega_programada_en
      AND v_s.responsable_numero_snapshot=trim(p_responsable_numero) AND v_guardados=v_items THEN
      RETURN NEXT v_s; RETURN;
    END IF;
    IF p_solicitud_id IS NULL THEN RAISE EXCEPTION 'idempotencia_cobertura_invalida'; END IF;
    IF EXISTS(SELECT FROM public.glovis_bandeja WHERE folio_id=v_s.id) THEN RAISE EXCEPTION 'folio_bandeja'; END IF;
    -- Serializa también contra el escaneo de las etiquetas del mismo folio.
    PERFORM id FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id FOR UPDATE;
    IF v_s.estado<>'confirmada' OR EXISTS(SELECT 1 FROM public.solicitudes_cobertura_items WHERE solicitud_id=v_s.id AND entregado_en IS NOT NULL) THEN
      RAISE EXCEPTION 'solicitud_ya_entregada';
    END IF;
    IF v_s.actualizado_en IS DISTINCT FROM p_version THEN RAISE EXCEPTION 'version_cobertura_desactualizada'; END IF;
    v_limite:=coalesce(v_s.entrega_programada_en,
      (p_fecha+CASE WHEN v_s.turno='turno_a' THEN time '10:00' WHEN v_s.zona='zona_vdc' THEN time '18:00' ELSE time '17:00' END) AT TIME ZONE 'America/Mexico_City');
    IF v_limite<v_ahora+interval '2 hours' THEN RAISE EXCEPTION 'anticipacion_cobertura_insuficiente'; END IF;
  END IF;
  IF p_entrega_programada_en IS NULL OR p_entrega_programada_en<v_ahora+interval '2 hours'
    OR timezone('America/Mexico_City',p_entrega_programada_en)::date<>p_fecha THEN
    RAISE EXCEPTION 'anticipacion_cobertura_insuficiente';
  END IF;
  SELECT * INTO v_menu FROM public.menus_cobertura WHERE fecha=p_fecha AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;
  -- En altas p_version es la versión del menú; en edición es la del folio.
  IF v_s.id IS NULL THEN
    IF p_version IS NULL OR p_version IS DISTINCT FROM v_menu.actualizado_en THEN
      RAISE EXCEPTION 'menu_cobertura_desactualizado';
    END IF;
  ELSE
    v_menu.opcion_1:=v_s.menu_snapshot->>'opcion_1';
    v_menu.opcion_2:=v_s.menu_snapshot->>'opcion_2';
    v_menu.opcion_3:=v_s.menu_snapshot->>'opcion_3';
  END IF;
  SELECT * INTO v_responsable FROM public.empleados WHERE numero_empleado=trim(p_responsable_numero) AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_items) x WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;
  SELECT string_agg(numero,', ') INTO v_error FROM (
    SELECT trim(x->>'numero_empleado') AS numero FROM jsonb_array_elements(p_items) x
    GROUP BY trim(x->>'numero_empleado') HAVING count(*)>1) r;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_repetidos:%',v_error; END IF;
  SELECT string_agg(coalesce(x->>'numero_empleado','(sin número)'),', ') INTO v_error
    FROM jsonb_array_elements(p_items) x LEFT JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true
    WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_no_encontrados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.solicitudes_cobertura_items i ON i.empleado_telefono=e.telefono AND i.fecha_servicio=p_fecha
    JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE s.turno=p_turno AND NOT (e.numero_empleado='10129' AND v_empleado.numero_empleado='10129') AND s.estado<>'cancelada' AND (v_s.id IS NULL OR s.id<>v_s.id);
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.pedidos r ON r.empleado_telefono=e.telefono AND r.fecha_menu=p_fecha AND r.turno=p_turno
    WHERE NOT (e.numero_empleado='10129' AND v_empleado.numero_empleado='10129');
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'regular_mismo_turno:%',v_error; END IF;

  -- Volver a leer el reloj tras los bloqueos. Rige el primer corte entre ambos turnos.
  v_ahora := clock_timestamp();
  IF v_ahora >= ((v_hoy + CASE WHEN p_turno='turno_a' OR v_s.turno='turno_a' THEN time '07:00' ELSE time '14:00' END)
                 AT TIME ZONE 'America/Mexico_City') THEN
    RAISE EXCEPTION 'cobertura_cerrada';
  END IF;
  IF v_s.id IS NULL THEN
    INSERT INTO public.solicitudes_cobertura(folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
      responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,entrega_programada_en,idempotencia,total_porciones)
    VALUES(p_folio,p_fecha,p_supervisor_id,v_empleado.numero_empleado,v_empleado.nombre,
      v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items))
    RETURNING id INTO v_id;
  ELSE
    v_id:=v_s.id;
    UPDATE public.solicitudes_cobertura SET responsable_telefono=v_responsable.telefono,
      responsable_numero_snapshot=v_responsable.numero_empleado,responsable_nombre_snapshot=v_responsable.nombre,
      zona=p_zona,turno=p_turno,entrega_programada_en=p_entrega_programada_en,idempotencia=coalesce(idempotencia,p_idempotencia),
      total_porciones=jsonb_array_length(p_items),actualizado_en=clock_timestamp() WHERE id=v_id;
    DELETE FROM public.solicitudes_cobertura_items i WHERE i.solicitud_id=v_id AND NOT EXISTS(
      SELECT 1 FROM jsonb_array_elements(p_items) x WHERE trim(x->>'numero_empleado')=i.empleado_numero_snapshot);
  END IF;
  INSERT INTO public.solicitudes_cobertura_items(solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto)
    SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
      CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true
    ON CONFLICT(solicitud_id,empleado_telefono) DO UPDATE SET opcion_id=excluded.opcion_id,opcion_texto=excluded.opcion_texto;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.autorizar_cobertura_extraordinaria(
  p_fecha date, p_turno varchar, p_zona varchar, p_folio text,
  p_responsable_numero text, p_items jsonb, p_autorizado_por varchar,
  p_motivo text, p_entrega_programada_en timestamptz, p_idempotencia uuid, p_menu_version timestamptz DEFAULT NULL
)
RETURNS SETOF public.solicitudes_cobertura
LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public AS $$
DECLARE
  v_ahora timestamptz := clock_timestamp();
  v_hoy date := timezone('America/Mexico_City',v_ahora)::date;
  v_menu public.menus_cobertura%ROWTYPE;
  v_responsable public.empleados%ROWTYPE;
  v_existente public.solicitudes_cobertura%ROWTYPE;
  v_id bigint;
  v_error text;
  v_items jsonb;
  v_guardados jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || p_fecha::text));
  IF p_fecha IS NULL OR p_fecha <> v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  IF p_autorizado_por IS NULL OR p_autorizado_por NOT IN ('admin','gerente') THEN
    RAISE EXCEPTION 'autorizacion_extraordinaria_invalida';
  END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF p_zona IS NULL OR p_zona NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'zona_invalida'; END IF;
  IF p_motivo IS NULL OR length(trim(p_motivo)) NOT BETWEEN 5 AND 500 THEN
    RAISE EXCEPTION 'motivo_extraordinario_invalido';
  END IF;
  IF p_idempotencia IS NULL THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'sin_alimentos';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',trim(x->>'numero_empleado'),'opcion_id',x->>'opcion_id') ORDER BY trim(x->>'numero_empleado'))
    INTO v_items FROM jsonb_array_elements(p_items) x;
  -- Reintentar una confirmación cuya respuesta se perdió devuelve el mismo folio.
  SELECT * INTO v_existente FROM public.solicitudes_cobertura WHERE idempotencia = p_idempotencia;
  IF FOUND THEN
    SELECT jsonb_agg(jsonb_build_object('numero_empleado',empleado_numero_snapshot,'opcion_id',opcion_id) ORDER BY empleado_numero_snapshot)
      INTO v_guardados FROM public.solicitudes_cobertura_items WHERE solicitud_id = v_existente.id;
    IF v_existente.fecha_servicio IS DISTINCT FROM p_fecha OR v_existente.turno IS DISTINCT FROM p_turno
      OR v_existente.zona IS DISTINCT FROM p_zona OR v_existente.autorizado_por IS DISTINCT FROM p_autorizado_por
      OR v_existente.motivo_autorizacion IS DISTINCT FROM trim(p_motivo)
      OR v_existente.entrega_programada_en IS DISTINCT FROM p_entrega_programada_en
      OR v_existente.responsable_numero_snapshot IS DISTINCT FROM trim(p_responsable_numero)
      OR v_guardados IS DISTINCT FROM v_items THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
    RETURN NEXT v_existente; RETURN;
  END IF;
  -- Se decide la ventana de entrega, sin reabrir el corte general del turno.
  IF p_entrega_programada_en IS NULL OR p_entrega_programada_en <= clock_timestamp()
    OR timezone('America/Mexico_City',p_entrega_programada_en)::date <> v_hoy THEN
    RAISE EXCEPTION 'entrega_extraordinaria_invalida';
  END IF;
  SELECT * INTO v_menu FROM public.menus_cobertura WHERE fecha=p_fecha AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;
  IF p_menu_version IS NULL OR p_menu_version IS DISTINCT FROM v_menu.actualizado_en THEN
    RAISE EXCEPTION 'menu_cobertura_desactualizado';
  END IF;
  SELECT * INTO v_responsable FROM public.empleados WHERE numero_empleado=trim(p_responsable_numero) AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) x
    WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;
  SELECT string_agg(numero,', ') INTO v_error FROM (
    SELECT trim(x->>'numero_empleado') AS numero FROM jsonb_array_elements(p_items) x
    GROUP BY trim(x->>'numero_empleado') HAVING count(*)>1
  ) repetidos;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_repetidos:%',v_error; END IF;
  SELECT string_agg(coalesce(x->>'numero_empleado','(sin número)'),', ') INTO v_error
    FROM jsonb_array_elements(p_items) x LEFT JOIN public.empleados e
      ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_no_encontrados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.solicitudes_cobertura_items i ON i.empleado_telefono=e.telefono AND i.fecha_servicio=p_fecha
    JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE s.turno=p_turno AND s.estado <> 'cancelada';
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.pedidos r ON r.empleado_telefono=e.telefono AND r.fecha_menu=p_fecha AND r.turno=p_turno;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'regular_mismo_turno:%',v_error; END IF;

  INSERT INTO public.solicitudes_cobertura (
    folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
    responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,
    origen,autorizado_por,motivo_autorizacion,entrega_programada_en,idempotencia,total_porciones
  ) VALUES (
    p_folio,p_fecha,NULL,p_autorizado_por,CASE WHEN p_autorizado_por='gerente' THEN 'Gerente' ELSE 'Administrador' END,
    v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',
    'extraordinaria',p_autorizado_por,trim(p_motivo),p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items)
  ) RETURNING id INTO v_id;
  INSERT INTO public.solicitudes_cobertura_items (
    solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto
  ) SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
    CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;
COMMIT;
-- Credenciales de envío generadas por el servidor. Una instalación por destinatario.
create table public.glovis_push_claves (
  id integer primary key check(id=1),
  publica text not null,
  privada text not null
);
create table public.glovis_push_avisos (
  perfil text primary key check(perfil in ('diana','10129')),
  instalacion uuid not null default gen_random_uuid(),
  suscripcion jsonb,
  supervisor_id bigint,
  version_sesion integer,
  ultimo_dia date,
  resultado text,
  actualizado timestamptz not null default now()
);
alter table public.glovis_push_claves enable row level security;
alter table public.glovis_push_avisos enable row level security;
revoke all on public.glovis_push_claves,public.glovis_push_avisos from public,anon,authenticated;
grant select,insert on public.glovis_push_claves to service_role;
grant select,insert,update on public.glovis_push_avisos to service_role;

-- Reserva atómica para evitar dos envíos al reiniciar o solapar procesos.
create function public.glovis_reservar_alertas()
returns table(destino text,dispositivo uuid,datos jsonb)
language sql security invoker set search_path='' as $$
  with local as (select timezone('America/Mexico_City',statement_timestamp()) as hora)
  update public.glovis_push_avisos a
    set ultimo_dia=l.hora::date,resultado='reservado'
    from local l
    where l.hora::time >= time '13:30' and l.hora::time < time '13:31'
      and a.suscripcion is not null and a.ultimo_dia is distinct from l.hora::date
      and exists(select 1 from public.glovis_bandeja b where b.fecha=l.hora::date and b.estado='pendiente')
      and (a.perfil='diana' or exists(
        select 1 from public.supervisores_cobertura s join public.empleados e on e.telefono=s.empleado_telefono
        where s.id=a.supervisor_id and e.numero_empleado='10129' and e.activo and s.activo
          and coalesce(s.version_sesion,1)=a.version_sesion and s.vigente_desde<=l.hora::date
          and (s.vigente_hasta is null or s.vigente_hasta>=l.hora::date)))
    returning a.perfil,a.instalacion,a.suscripcion;
$$;
revoke all on function public.glovis_reservar_alertas() from public,anon,authenticated;
grant execute on function public.glovis_reservar_alertas() to service_role;

-- v116
BEGIN;
-- Cada edición conserva su propia revisión. La recepción se mide en el servidor.
create table public.glovis_historial_b (
  revision uuid primary key,
  fecha date not null, numero text not null, nombre text not null, zona text not null,
  platillo text not null, solicitud timestamptz, bandeja timestamptz not null,
  visible timestamptz, reemplazada timestamptz
);
create index glovis_historial_b_fecha on public.glovis_historial_b(fecha);
create table public.glovis_historial_push (
  fecha date not null, perfil text not null, resultado text not null, registrado timestamptz,
  primary key(fecha,perfil)
);
alter table public.glovis_historial_b enable row level security;
alter table public.glovis_historial_push enable row level security;
revoke all on public.glovis_historial_b,public.glovis_historial_push from public,anon,authenticated;
grant select,insert,update on public.glovis_historial_b,public.glovis_historial_push to service_role;

create function public.glovis_historico_b() returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if tg_op='UPDATE' then
    if old.revision=new.revision then return new; end if;
    update public.glovis_historial_b set reemplazada=new.registrado_en where revision=old.revision;
  end if;
  insert into public.glovis_historial_b(revision,fecha,numero,nombre,zona,platillo,solicitud,bandeja)
    select new.revision,new.fecha,e.numero_empleado,e.nombre,new.zona,new.platillo,statement_timestamp(),new.registrado_en
    from public.empleados e where e.telefono=new.telefono;
  return new;
end; $$;
create trigger glovis_historico_b after insert or update of revision on public.glovis_bandeja
for each row execute function public.glovis_historico_b();
insert into public.glovis_historial_b(revision,fecha,numero,nombre,zona,platillo,bandeja)
select b.revision,b.fecha,coalesce(e.numero_empleado,'—'),coalesce(e.nombre,'—'),b.zona,b.platillo,b.registrado_en
from public.glovis_bandeja b join public.empleados e on e.telefono=b.telefono on conflict do nothing;

create function public.glovis_historico_push() returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if new.ultimo_dia is not null and new.resultado is not null then
    insert into public.glovis_historial_push values(new.ultimo_dia,new.perfil,new.resultado,clock_timestamp())
      on conflict(fecha,perfil) do update set resultado=excluded.resultado,registrado=excluded.registrado;
  end if;
  return new;
end; $$;
create trigger glovis_historico_push after update of ultimo_dia,resultado on public.glovis_push_avisos
for each row execute function public.glovis_historico_push();
insert into public.glovis_historial_push(fecha,perfil,resultado)
select ultimo_dia,perfil,resultado from public.glovis_push_avisos where ultimo_dia is not null and resultado is not null
on conflict do nothing;

-- Solo se registran revisiones que siguen en la bandeja de hoy.
create function public.glovis_bandeja_visible(p_supervisor bigint,p_revisiones uuid[])
returns void language sql security invoker set search_path='' as $$
  update public.glovis_historial_b h set visible=clock_timestamp()
    where h.visible is null and h.revision=any(p_revisiones)
      and h.fecha=timezone('America/Mexico_City',now())::date and h.reemplazada is null
      and exists(select 1 from public.supervisores_cobertura s join public.empleados e on e.telefono=s.empleado_telefono
        where s.id=p_supervisor and s.activo and e.activo and e.numero_empleado='10129'
        and s.vigente_desde<=h.fecha and (s.vigente_hasta is null or s.vigente_hasta>=h.fecha));
$$;

create function public.glovis_bitacora_b(p_fecha date) returns jsonb
language sql security invoker set search_path='' as $$
with filas as (
  select h.numero,h.nombre,h.zona,h.platillo,h.revision,h.solicitud,h.bandeja,h.visible,
    case when h.reemplazada is not null then 'Sustituida'
         when s.estado='cancelada' then 'Cancelada'
         when b.estado='pendiente' and now()>=(p_fecha+time '14:00') at time zone 'America/Mexico_City' then 'Vencida'
         when b.estado='aprobada' then 'Aprobada' when b.estado='rechazada' then 'Rechazada'
         else 'Pendiente' end as estado,
    coalesce(h.reemplazada,s.cancelado_en,b.resuelto_en) as accion,
    coalesce(s.autorizado_por,s.supervisor_numero_snapshot,e.numero_empleado) as actor,
    s.folio,s.motivo_autorizacion as motivo,'Solicitud' as origen,
    coalesce(b.menu_version=m.actualizado_en and m.activo and u.activo,false) as vigente,
    b.resuelto_en as decision,b.opcion
  from public.glovis_historial_b h left join public.glovis_bandeja b using(revision)
  left join public.empleados u on u.telefono=b.telefono
  left join public.menus_cobertura m on m.fecha=b.fecha
  left join public.solicitudes_cobertura s on s.id=b.folio_id
  left join public.supervisores_cobertura sup on sup.id=b.supervisor_id
  left join public.empleados e on e.telefono=sup.empleado_telefono
  where h.fecha=p_fecha
  union all
  select i.empleado_numero_snapshot,i.empleado_nombre_snapshot,s.zona,i.opcion_texto,null,null,null,null,
    case when s.estado='cancelada' then 'Cancelada' else 'Confirmada' end,
    coalesce(s.cancelado_en,s.creado_en),coalesce(s.autorizado_por,s.supervisor_numero_snapshot),
    s.folio,s.motivo_autorizacion,case when s.origen='extraordinaria' then 'Extraordinaria' else 'Manual' end,false,s.creado_en,i.opcion_id
  from public.solicitudes_cobertura s join public.solicitudes_cobertura_items i on i.solicitud_id=s.id
  where s.fecha_servicio=p_fecha and s.turno='turno_b' and not exists
    (select from public.glovis_bandeja b where b.folio_id=s.id and b.telefono=i.empleado_telefono)
)
select jsonb_build_object('fecha',p_fecha,'ahora',timezone('America/Mexico_City',now()),
  'filas',coalesce((select jsonb_agg(f order by coalesce(f.bandeja,f.accion),f.numero) from filas f),'[]'::jsonb),
  'avisos',coalesce((select jsonb_agg(p) from public.glovis_historial_push p where p.fecha=p_fecha),'[]'::jsonb),
  'menu',(select jsonb_build_object('version',actualizado_en,'opciones',jsonb_build_array(opcion_1,opcion_2,opcion_3))
    from public.menus_cobertura where fecha=p_fecha and activo));
$$;
revoke all on function public.glovis_bitacora_b(date),public.glovis_bandeja_visible(bigint,uuid[]),
 public.glovis_historico_push(),public.glovis_historico_b() from public,anon,authenticated;
grant execute on function public.glovis_bitacora_b(date),public.glovis_bandeja_visible(bigint,uuid[]) to service_role;
ALTER TABLE public.solicitudes_cobertura DROP CONSTRAINT cobertura_origen_autorizado;
ALTER TABLE public.solicitudes_cobertura ADD CONSTRAINT cobertura_origen_autorizado CHECK (
  (origen='supervisor' AND supervisor_id IS NOT NULL AND autorizado_por IS NULL AND motivo_autorizacion IS NULL
    AND ((entrega_programada_en IS NULL AND idempotencia IS NULL)
      OR (entrega_programada_en IS NOT NULL AND idempotencia IS NOT NULL)))
  OR
  (origen='extraordinaria' AND supervisor_id IS NULL AND autorizado_por IN ('admin','gerente','diana')
    AND autorizado_por IS NOT NULL AND motivo_autorizacion IS NOT NULL
    AND length(trim(motivo_autorizacion)) BETWEEN 5 AND 500
    AND entrega_programada_en IS NOT NULL AND idempotencia IS NOT NULL)
);

CREATE OR REPLACE FUNCTION public.autorizar_cobertura_extraordinaria(
  p_fecha date, p_turno varchar, p_zona varchar, p_folio text,
  p_responsable_numero text, p_items jsonb, p_autorizado_por varchar,
  p_motivo text, p_entrega_programada_en timestamptz, p_idempotencia uuid, p_menu_version timestamptz DEFAULT NULL
)
RETURNS SETOF public.solicitudes_cobertura
LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog, public AS $$
DECLARE
  v_ahora timestamptz := clock_timestamp();
  v_hoy date := timezone('America/Mexico_City',v_ahora)::date;
  v_menu public.menus_cobertura%ROWTYPE;
  v_responsable public.empleados%ROWTYPE;
  v_existente public.solicitudes_cobertura%ROWTYPE;
  v_id bigint;
  v_error text;
  v_items jsonb;
  v_guardados jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('cobertura:' || p_fecha::text));
  IF p_fecha IS NULL OR p_fecha <> v_hoy THEN RAISE EXCEPTION 'fecha_cobertura_invalida'; END IF;
  IF p_autorizado_por IS NULL OR p_autorizado_por NOT IN ('admin','gerente','diana') THEN
    RAISE EXCEPTION 'autorizacion_extraordinaria_invalida';
  END IF;
  IF p_turno IS NULL OR p_turno NOT IN ('turno_a','turno_b') THEN RAISE EXCEPTION 'turno_cobertura_invalido'; END IF;
  IF p_zona IS NULL OR p_zona NOT IN ('zona_vdc','zona_refris') THEN RAISE EXCEPTION 'zona_invalida'; END IF;
  IF p_motivo IS NULL OR length(trim(p_motivo)) NOT BETWEEN 5 AND 500 THEN
    RAISE EXCEPTION 'motivo_extraordinario_invalido';
  END IF;
  IF p_idempotencia IS NULL THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'sin_alimentos';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('numero_empleado',trim(x->>'numero_empleado'),'opcion_id',x->>'opcion_id') ORDER BY trim(x->>'numero_empleado'))
    INTO v_items FROM jsonb_array_elements(p_items) x;
  -- Reintentar una confirmación cuya respuesta se perdió devuelve el mismo folio.
  SELECT * INTO v_existente FROM public.solicitudes_cobertura WHERE idempotencia = p_idempotencia;
  IF FOUND THEN
    SELECT jsonb_agg(jsonb_build_object('numero_empleado',empleado_numero_snapshot,'opcion_id',opcion_id) ORDER BY empleado_numero_snapshot)
      INTO v_guardados FROM public.solicitudes_cobertura_items WHERE solicitud_id = v_existente.id;
    IF v_existente.fecha_servicio IS DISTINCT FROM p_fecha OR v_existente.turno IS DISTINCT FROM p_turno
      OR v_existente.zona IS DISTINCT FROM p_zona OR v_existente.autorizado_por IS DISTINCT FROM p_autorizado_por
      OR v_existente.motivo_autorizacion IS DISTINCT FROM trim(p_motivo)
      OR v_existente.entrega_programada_en IS DISTINCT FROM p_entrega_programada_en
      OR v_existente.responsable_numero_snapshot IS DISTINCT FROM trim(p_responsable_numero)
      OR v_guardados IS DISTINCT FROM v_items THEN RAISE EXCEPTION 'idempotencia_extraordinaria_invalida'; END IF;
    RETURN NEXT v_existente; RETURN;
  END IF;
  IF p_autorizado_por='diana' THEN
    IF p_turno<>'turno_b' OR p_responsable_numero IS DISTINCT FROM '10129'
       OR clock_timestamp() < (p_fecha+time '14:00') AT TIME ZONE 'America/Mexico_City'
       OR p_entrega_programada_en IS DISTINCT FROM ((p_fecha+CASE WHEN p_zona='zona_vdc' THEN time '18:00' ELSE time '17:30' END) AT TIME ZONE 'America/Mexico_City')
       THEN RAISE EXCEPTION 'ventana_diana'; END IF;
    IF EXISTS (
      SELECT FROM jsonb_array_elements(p_items) x
      LEFT JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
      LEFT JOIN public.glovis_bandeja b ON b.fecha=p_fecha AND b.telefono=e.telefono
      WHERE coalesce(x->>'numero_empleado','') !~ '^[0-9]+$'
        OR (b.revision IS NULL AND x->>'revision' IS NOT NULL)
        OR (b.revision IS NOT NULL AND (b.estado<>'pendiente' OR b.revision::text IS DISTINCT FROM x->>'revision'
          OR b.zona<>p_zona OR b.opcion IS DISTINCT FROM x->>'opcion_id' OR b.menu_version IS DISTINCT FROM p_menu_version))
    ) THEN RAISE EXCEPTION 'revision_diana'; END IF;
  END IF;
  -- Se decide la ventana de entrega, sin reabrir el corte general del turno.
  IF p_entrega_programada_en IS NULL OR p_entrega_programada_en <= clock_timestamp()
    OR timezone('America/Mexico_City',p_entrega_programada_en)::date <> v_hoy THEN
    RAISE EXCEPTION 'entrega_extraordinaria_invalida';
  END IF;
  SELECT * INTO v_menu FROM public.menus_cobertura WHERE fecha=p_fecha AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'menu_cobertura_no_disponible'; END IF;
  IF p_menu_version IS NULL OR p_menu_version IS DISTINCT FROM v_menu.actualizado_en THEN
    RAISE EXCEPTION 'menu_cobertura_desactualizado';
  END IF;
  SELECT * INTO v_responsable FROM public.empleados WHERE numero_empleado=trim(p_responsable_numero) AND activo=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'responsable_no_encontrado'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) x
    WHERE x->>'opcion_id' IS NULL OR x->>'opcion_id' NOT IN ('especial_1','especial_2','especial_3')) THEN
    RAISE EXCEPTION 'opcion_especial_invalida';
  END IF;
  SELECT string_agg(numero,', ') INTO v_error FROM (
    SELECT trim(x->>'numero_empleado') AS numero FROM jsonb_array_elements(p_items) x
    GROUP BY trim(x->>'numero_empleado') HAVING count(*)>1
  ) repetidos;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_repetidos:%',v_error; END IF;
  SELECT string_agg(coalesce(x->>'numero_empleado','(sin número)'),', ') INTO v_error
    FROM jsonb_array_elements(p_items) x LEFT JOIN public.empleados e
      ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true WHERE e.telefono IS NULL;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_no_encontrados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.solicitudes_cobertura_items i ON i.empleado_telefono=e.telefono AND i.fecha_servicio=p_fecha
    JOIN public.solicitudes_cobertura s ON s.id=i.solicitud_id
    WHERE s.turno=p_turno AND s.estado <> 'cancelada';
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'empleados_ya_asignados:%',v_error; END IF;
  SELECT string_agg(e.numero_empleado,', ') INTO v_error
    FROM jsonb_array_elements(p_items) x
    JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado')
    JOIN public.pedidos r ON r.empleado_telefono=e.telefono AND r.fecha_menu=p_fecha AND r.turno=p_turno;
  IF v_error IS NOT NULL THEN RAISE EXCEPTION 'regular_mismo_turno:%',v_error; END IF;

  IF p_autorizado_por='diana' AND clock_timestamp()>=p_entrega_programada_en THEN RAISE EXCEPTION 'ventana_diana'; END IF;
  INSERT INTO public.solicitudes_cobertura (
    folio,fecha_servicio,supervisor_id,supervisor_numero_snapshot,supervisor_nombre_snapshot,
    responsable_telefono,responsable_numero_snapshot,responsable_nombre_snapshot,zona,turno,estado,
    origen,autorizado_por,motivo_autorizacion,entrega_programada_en,idempotencia,total_porciones
  ) VALUES (
    p_folio,p_fecha,NULL,p_autorizado_por,CASE WHEN p_autorizado_por='diana' THEN 'Diana Ibarra' WHEN p_autorizado_por='gerente' THEN 'Gerente' ELSE 'Administrador' END,
    v_responsable.telefono,v_responsable.numero_empleado,v_responsable.nombre,p_zona,p_turno,'confirmada',
    'extraordinaria',p_autorizado_por,trim(p_motivo),p_entrega_programada_en,p_idempotencia,jsonb_array_length(p_items)
  ) RETURNING id INTO v_id;
  INSERT INTO public.solicitudes_cobertura_items (
    solicitud_id,fecha_servicio,empleado_telefono,empleado_numero_snapshot,empleado_nombre_snapshot,opcion_id,opcion_texto
  ) SELECT v_id,p_fecha,e.telefono,e.numero_empleado,e.nombre,x->>'opcion_id',
    CASE x->>'opcion_id' WHEN 'especial_1' THEN v_menu.opcion_1 WHEN 'especial_2' THEN v_menu.opcion_2 ELSE v_menu.opcion_3 END
    FROM jsonb_array_elements(p_items) x JOIN public.empleados e ON e.numero_empleado=trim(x->>'numero_empleado') AND e.activo=true;
  IF p_autorizado_por='diana' THEN
    UPDATE public.glovis_bandeja b SET estado='aprobada',resuelto_en=clock_timestamp(),folio_id=v_id
    FROM public.solicitudes_cobertura_items i
    WHERE i.solicitud_id=v_id AND i.empleado_telefono=b.telefono AND b.fecha=p_fecha AND b.estado='pendiente';
  END IF;
  RETURN QUERY SELECT * FROM public.solicitudes_cobertura WHERE id=v_id;
END;
$$;

COMMIT;
