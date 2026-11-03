/// La linterna de la cámara es opcional y se ofrece de 6 de la tarde a 6 de
/// la mañana: de día no ayuda a ver y gasta batería.
bool torchAvailableAt(DateTime time) => time.hour >= 18 || time.hour < 6;

const torchDaytimeMessage =
    'La linterna solo se puede encender desde las 6 de la tarde.';
const torchNeedsCameraMessage =
    'La linterna funciona con la cámara: abre explorar entorno y pídemela.';
const torchOnMessage = 'Linterna encendida.';
const torchOffMessage = 'Linterna apagada.';
const torchFailedMessage = 'No pude encender la linterna en este teléfono.';
