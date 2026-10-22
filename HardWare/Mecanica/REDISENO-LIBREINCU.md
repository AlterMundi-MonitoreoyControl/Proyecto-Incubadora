# Rediseño mecánico de LibreIncu

## Estado de referencia

El modelo actual de trabajo se encuentra en `/home/pablo/repos/2Incubadora/Rediseno`.
Los archivos `Incubadora-Final.*` son versiones antiguas y no deben utilizarse como
fuente del rediseño.

La referencia general actual es `LibreIncu.FCStd`/`LibreIncu.stl`. El archivo FCStd
contiene la geometría importada de la incubadora completa y se conserva como modelo
"as built". La nueva asamblea paramétrica debe construirse separadamente, con piezas
y relaciones mecánicas identificadas.

## Cámara de incubación

| Parámetro | Valor |
|---|---:|
| Ancho interno | 470 mm |
| Profundidad interna | 500 mm |
| Alto interno | 970 mm |
| Bandejas | 400 × 400 mm |
| Separación vertical entre ejes | 120 mm |
| Distancia entre la bandeja pivotante y la pared | 30 mm |

Los tres ejes tienen 120 mm entre centros; por lo tanto, la separación entre el eje
superior y el inferior es de 240 mm.

## Sistema de rotación existente

El husillo THSL no se modifica. También se conservan como interfaces existentes:

- husillo vertical;
- dos tuercas THSL montadas en el carro;
- soportes KP08 y acople del motor;
- finales de carrera y su recorrido;
- posición general del conjunto respecto de la carcasa.

El carro plegado se desplaza verticalmente sobre el husillo. Su corredera acciona,
mediante un perno seguidor, la primera bandeja. Las tres bandejas se vinculan con una
varilla, tres bujes y tres pernos. Cada bandeja gira sobre un eje central sostenido
por dos soportes laterales tipo KL08, con seis soportes en total.

La pieza CAD de referencia del carro es `carro_portatuercas_corredera.FCStd`.
Antes de usarla como pieza paramétrica maestra debe repararse el redondeo que tiene
una referencia de arista inválida.

## Deflector de aire

El deflector es una chapa plegada de aluminio de 0,5 mm, ubicada a 300 mm de la
base y a 70 mm del fondo de la cámara.

- Inclinación general: 20° hacia abajo.
- Planos formados: 115 mm, 60 mm y 50 mm.
- Pliegues: 60° y 30°.
- Ancho libre entre lengüetas laterales: 470 mm.
- Lengüetas laterales de fijación: 15 mm por lado.
- Ancho total nominal de la pieza plegada: 500 mm.

Las lengüetas se fijan a las paredes laterales. El desarrollo plano debe considerar
el espesor de 0,5 mm, el radio de plegado y la tolerancia de plegado.

## Próximas verificaciones CAD

1. Reconstruir la asamblea paramétrica sin modificar el husillo ni sus soportes.
2. Ubicar los tres ejes con 120 mm entre centros.
3. Validar la corredera del carro en todo el recorrido de los finales de carrera.
4. Validar la vinculación de las tres bandejas y sus holguras con la cámara de 470 ×
   500 × 970 mm.
5. Modelar el deflector como chapa de tres planos con lengüetas de 15 mm.
6. Verificar que el deflector no interfiera con la bandeja inferior ni obstruya el
   flujo del ventilador.

La documentación de montaje se mantiene en
[EnsambladoLibreIncu](https://hackmd.io/@pablomonte/EnsambladoLibreIncu).
