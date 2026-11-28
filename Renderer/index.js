import { protectSlideText } from './contrast.js';
import PptxRenderer from 'pptx-browser';

const deck = new PptxRenderer();
window.openDeck = async function (base64) {
    const bytes = Uint8Array.from(atob(base64), c => c.charCodeAt(0));
    await deck.load(bytes);
    return deck.slideCount;
};
window.drawSlide = async function (index) {
    const canvas = document.createElement('canvas');
    protectSlideText(canvas);
    const {cx, cy} = deck.slideSize;
    const width = Math.min(1920, Math.round(1920 * cx / cy));
    await deck.renderSlide(index, canvas, Math.max(1, width));
    return canvas.toDataURL('image/png').split(',')[1];
};

window.readSlideText = async function (index) {
    const slide = await deck.extractSlide(index);
    return [
        ...slide.textShapes.map(shape => shape.text),
        ...slide.tables.map(table => table.text),
        ...slide.charts.map(chart => [...chart.seriesNames, ...chart.categories].join('، '))
    ].filter(Boolean).join('\n');
};
